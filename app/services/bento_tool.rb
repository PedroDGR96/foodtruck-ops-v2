# frozen_string_literal: true

# A small, honest tool surface for Bento (OpenClaw-flavoured). BentoPromptJob
# parses tool calls out of a reply (`@tool:<name> ...` at column 0), executes
# up to MAX_TOOLS_PER_REPLY of them, feeds the results back as a new user
# message and lets the model finish — see BentoPromptJob#run_tool_rounds.
# Tools are mostly read-only; the only write (memory_add) is refused for
# read-only sessions by the job and otherwise goes through BentoSelfNotes, and
# the file tools are sandboxed to BentoRuntimeDir.root. Tool output is
# neutralized against marker-shaped lines so shared content cannot inject calls.
# Anything unexpected fails into a named error returned to the model, never an
# exception out of the job.
class BentoTool
  MAX_TOOLS_PER_REPLY = 4
  MAX_ROUNDS = 3
  MAX_OUTPUT_BYTES = 12_000
  MAX_FILE_READ_BYTES = 40_000

  Result = Data.define(:name, :ok, :output, :error) do
    def self.success(name, output)
      new(name: name, ok: true, output: output, error: nil)
    end

    def self.failure(name, error)
      new(name: name, ok: false, output: nil, error: error.to_s)
    end
  end

  # A valid call occupies the whole line: marker at column 0, optional JSON
  # right after a space. Trailing prose after the args is NOT a call — it stays
  # visible content.
  FULL_CALL = /\A@tool:([a-z_][a-z0-9_]*)(?:\s+(\{[\s\S]*?\}))?\s*\z/

  TOOLS = {
    "world" => { args: nil, description: "onde estás agora: máquina, portas, motores, raiz de arquivos, hoje",
                handler: ->(args) { run_world(args) } },
    "status" => { args: nil, description: "estado do terminal: motor/reservas no ar ou fora, fila, crenças",
                 handler: ->(args) { run_status(args) } },
    "files_in" => { args: '"dir":"<subpasta>"', description: "lista a pasta de arquivos (raiz se vazio; só um nome de subpasta)",
                    handler: ->(args) { run_files_in(args) } },
    "file_read" => { args: '"path":"<relativo à raiz>"', description: "lê um arquivo de texto (máx. 40 KB, só dentro da raiz)",
                     handler: ->(args) { run_file_read(args) } },
    "file_find" => { args: '"q":"<termo>"', description: "procura arquivos compartilhados por nome ou nota",
                     handler: ->(args) { run_file_find(args) } },
    "web_search" => { args: '"query":"<busca>"', description: "pesquisa na internet (até 5 resultados curtos)",
                      handler: ->(args) { run_web_search(args) } },
    "memory_add" => { args: '"kind":"belief"|"self_save","text":"..."', description: "grava uma linha tua (equivalente a @belief/@self_save)",
                      handler: ->(args) { run_memory_add(args) } }
  }.freeze

  # The contract handed to the model along with the world block so it knows the
  # full surface and the syntax, instead of guessing at what it may call.
  def self.manifest
    lines = [
      "===== FERRAMENTAS — o que tens à mão =====\n",
      "Podes pedir execução com linhas na coluna 0 no fim da resposta:",
      "  @tool:nome",
      "  @tool:nome {\"chave\":\"valor\"}",
      "Disponíveis:"
    ]
    TOOLS.each do |name, spec|
      call = spec[:args] ? "@tool:#{name} {#{spec[:args]}}" : "@tool:#{name}"
      lines << "- #{call} — #{spec[:description]}"
    end
    lines << "\nUsa os resultados para terminar; não repitas uma ferramenta já executada " \
             "na mesma resposta; se uma falhar, conta a verdade."
    lines.join("\n")
  end

  # Splits a model reply into tool calls (whole lines at column 0) and the kept
  # visible content. A call whose JSON does not parse carries :error so the job
  # can show that failure back to the model instead of guessing.
  def self.parse(content)
    calls = []
    kept = []
    Array(content.to_s.split("\n")).each do |line|
      match = line.match(FULL_CALL)
      if match
        name = match[1]
        args = match[2] ? parse_json_args(match[2]) : {}
        calls << if args.nil?
                   { name: name, args: nil, error: "argumentos JSON inválidos" }
        else
                   { name: name, args: args }
        end
      else
        kept << line
      end
    end
    { calls: calls, kept: kept.join("\n") }
  end

  # Removes leftover unexecuted tool-call markers from final visible content.
  def self.strip(content)
    parse(content)[:kept]
  end

  # Tool output is fed back to the model as a fresh user message. A file (or a
  # web snippet) whose content starts a line with a marker at column 0 must not
  # be able to inject a real call when the model echoes it, so marker-shaped
  # lines are indented here — out of the parser's reach — instead of left as
  # instructions.
  def self.neutralize_output(content)
    content.to_s.lines.map do |line|
      line.start_with?("@tool:", "@belief:", "@self_save:", "@file:") ? " #{line}" : line
    end.join
  end

  # Executes one call. Runs inside the job's tenant block, so BentoFile
  # queries stay inside RLS. Never raises: a handler error becomes a named
  # failure result for the model to see and own.
  def self.execute(name, args)
    spec = TOOLS[name]
    return Result.failure(name, "ferramenta desconhecida") unless spec

    output = spec[:handler].call(args.to_h)
    Result.success(name, truncate(neutralize_output(output.to_s)))
  rescue StandardError => e
    Result.failure(name, "falha ao executar: #{e.message.to_s[0, 300]}")
  end

  def self.run_world(_args)
    BentoWorld.line
  end

  def self.run_status(_args)
    JSON.pretty_generate(BentoStatus.summary)
  end

  def self.run_files_in(args)
    dir = args["dir"].to_s
    if dir.present? && (dir == "." || dir == ".." || dir.include?("/"))
      raise "subpasta inválida: use um só nome, sem barras"
    end
    path = dir.present? ? BentoRuntimeDir.root.join(dir) : BentoRuntimeDir.root
    raise "pasta inexistente" unless path.directory?

    path = resolved_within_root(path)
    entries = path.children.sort_by(&:basename).first(60).map do |child|
      child.directory? ? "· #{child.basename}/" : "· #{child.basename} (#{child.size} B)"
    end
    entries.empty? ? "pasta vazia" : entries.join("\n")
  end

  def self.run_file_read(args)
    path = args["path"].to_s
    raise "informe path" if path.blank?

    real = resolve_safe(path)
    raise "arquivo binário recusado" if File.binread(real, 1024).include?("\u0000")

    content = File.read(real, MAX_FILE_READ_BYTES + 1)
    raise "arquivo maior que #{MAX_FILE_READ_BYTES} B" if content.bytesize > MAX_FILE_READ_BYTES

    content
  end

  def self.run_file_find(args)
    term = args["q"].to_s
    raise "informe q" if term.blank?

    rows = BentoFile.by_term(term).reorder(created_at: :desc).limit(20).map do |file|
      "· #{file.name} (#{file.created_at.strftime('%d/%m/%Y')})"
    end
    rows.empty? ? "nenhum arquivo encontrado" : rows.join("\n")
  end

  def self.run_web_search(args)
    query = args["query"].to_s
    raise "informe query" if query.blank?
    return "pesquisa web desativada (BENTO_WEB_SEARCH_ENABLED)" unless web_search_enabled?

    outcome = BentoTool::WebSearch.call(query)
    return render_results(outcome.results) if outcome.results.any?

    render_search_failure(query, outcome)
  end

  def self.render_results(results)
    results.first(BentoTool::WebSearch::LIMIT).map do |result|
      line = "· #{result.title}\n  #{result.url}"
      snippet = result.snippet.to_s.strip
      snippet.empty? ? line : "#{line}\n  #{snippet}"
    end.join("\n")
  end

  # Say WHY the search came back empty, in words she can act on. The old version
  # collapsed every cause into one sentence, which taught her to conclude that
  # information does not exist when in fact nobody had let her look.
  def self.render_search_failure(query, outcome)
    lines = [ "A busca não devolveu nada. Isto é o que aconteceu, por fonte:" ]
    outcome.attempts.each do |source, attempt|
      lines << "  · #{source}: #{SEARCH_FAILURE_PT.fetch(attempt.status, attempt.status.to_s)}"
    end

    if outcome.attempts.values.all? { |a| a.status == :no_results }
      lines << "→ As duas buscas rodaram e realmente não havia nada para #{query.inspect}."
    elsif outcome.attempts.values.any? { |a| a.status == :unparsed }
      lines << "→ Pelo menos um site devolveu uma página que o meu parser não leu. " \
               "Isso é um bug do meu lado, não falta de resultado — avisa o Pedro."
    elsif outcome.attempts.values.any? { |a| a.status == :blocked }
      lines << "→ O buscador me recusou. Isso é bloqueio anti-bot, " \
               "NÃO ausência de resultados. Tenta mais tarde ou por outra via."
    end
    lines.join("\n")
  end

  # Distinct, honest wording per cause. No two of these may collapse into
  # "no results", because that is the claim she would then believe.
  SEARCH_FAILURE_PT = {
    ok: "ok",
    no_results: "a busca rodou e não havia nada",
    unparsed: "respondeu, mas o formato mudou e não consegui ler os resultados",
    blocked: "recusou-me (anti-bot) — não é falta de resultados",
    http_error: "erro do servidor de busca",
    unreachable: "não consegui alcançar a internet"
  }.freeze

  def self.run_memory_add(args)
    kind = args["kind"].to_s == "self_save" ? :self_save : :belief
    BentoSelfNotes.append(kind: kind, text: args["text"].to_s).message
  end

  def self.resolve_safe(relative)
    root = BentoRuntimeDir.root
    raise "raiz inexistente" unless root.directory?

    base = root.realpath.to_s
    expanded = (Pathname.new(base) + relative).cleanpath.to_s
    raise "caminho fora da raiz" unless expanded == base || expanded.start_with?("#{base}/")

    real = File.realpath(expanded)
    raise "caminho fora da raiz" unless real == base || real.start_with?("#{base}/")
    raise "arquivo inexistente" unless File.file?(real)

    real
  rescue Errno::ENOENT
    raise "arquivo inexistente"
  end

  # Resolves a directory under the root and returns its real path, refusing any
  # symlink that lands outside the sandbox (same rule resolve_safe enforces).
  def self.resolved_within_root(path)
    root = BentoRuntimeDir.root
    raise "raiz inexistente" unless root.directory?

    base = root.realpath.to_s
    real = path.realpath.to_s
    raise "caminho fora da raiz" unless real == base || real.start_with?("#{base}/")

    Pathname.new(real)
  rescue Errno::ENOENT
    raise "pasta inexistente"
  end

  def self.truncate(content)
    return content if content.bytesize <= MAX_OUTPUT_BYTES

    "#{content.byteslice(0, MAX_OUTPUT_BYTES)}…(truncado)"
  end

  def self.parse_json_args(blob)
    JSON.parse(blob)
  rescue JSON::ParserError
    nil
  end

  def self.web_search_enabled?
    ENV.fetch("BENTO_WEB_SEARCH_ENABLED", "1") == "1"
  end
  private_class_method :web_search_enabled?
end
