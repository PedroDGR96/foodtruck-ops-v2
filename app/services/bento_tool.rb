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

  # Files that define who Bento is, and the prompts that shape how she answers.
  #
  # BentoRuntimeDir.root DEFAULTS to config/bento, on purpose, so that
  # runtime state survives image rebuilds and container recreation (compose
  # bind-mounts the repo). The cost of that durability is that the tool sandbox
  # and the sacred tree are the SAME directory by default, so root containment
  # alone does not protect anything: file_read would happily serve
  # bento-memory.md -- the block that decides who she is -- to the model
  # reading it, and files-tool.txt, which describes her own access, to a
  # prompt that could then be reasoned about.
  #
  # Moving the default off-repo would trade this security boundary for a
  # durability one and needs a volume, which is Pedro's call, not a code fix.
  # The boundary belongs here instead: refused BY NAME, so it holds whether the
  # root is the default, an override, or something moved later. Checked after
  # realpath, so a symlink with an innocent name cannot reach these.
  #
  # bento-self.md is deliberately NOT listed. It is runtime state she writes and
  # Traycer legitimately reads it. notices/ and self-notes/ are per-tenant or
  # root-owned and are not the identity block.
  SACRED_FILES = %w[
    bento-memory.md
    bento-system.txt
    coder-system.txt
    coder-directive.txt
    files-tool.txt
    testing-system.txt
  ].freeze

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
    # She cannot hear. Her model's projector is image-only, so music is not a
    # sense she has -- it is a fact about the room, arriving the way the clock
    # and the terminal status arrive. The player lives on the HOST (mpv is not
    # installed in this container) and is reached over loopback, like her TTS
    # daemons. `music_stop` takes no argument by design: she can stop what she
    # started and cannot name anything else.
    "music_list" => { args: '"filter":"<busca, opcional>"', description: "a música de Pedro que podes escolher",
                      handler: ->(args) { run_music_list(args) } },
    "music_play" => { args: '"track":"<nome exacto do ficheiro>"', description: "toca uma faixa da biblioteca",
                      handler: ->(args) { run_music_play(args) } },
    "music_stop" => { args: nil, description: "para a música que tu começaste",
                      handler: ->(args) { run_music_stop(args) } },
    "memory_add" => { args: '"kind":"belief"|"self_save","text":"..."', description: "grava uma linha tua (equivalente a @belief/@self_save)",
                      handler: ->(args) { run_memory_add(args) } },
    "consequence_write" => {
      args: '"said":"...","predicted":"...","shape":"confirm_truth"|' \
            '"permission"|"request_reassurance"|"jealousy"|"other"',
      description: "compromete-te por escrito ANTES de falares: o que vais dizer, o que " \
                   "prevês que ele sinta, e que forma tem. escreve antes de responder, não depois",
      handler: ->(args) { run_consequence_write(args) }
    },
    # Propostas de melhoria: o único "write" que a Bento pode fazer sem mexer em
    # código nem memória — regista título/problema/mudança/evidência em
    # bento_proposals/ e pára aí. O resto do ciclo (isolamento, portão, revisão,
    # porta humana) corre fora deste handler, à mão.
    #
    # Não entra em READ_ONLY_TOOLS, e isso é deliberado mesmo que o comentário do
    # outro lado diga o contrário: propor é escrever em disco, e a allowlist falha
    # fechada. Registar um pedido não é o mesmo que não alterar nada.
    "proposal_file" => { args: '"title":"...","problem":"...","change":"<diff ou spec>","evidence":"..."',
                         description: "regista uma proposta de melhoria (só proposta, nunca mexe no código)",
                         handler: ->(args) { run_proposal_file(args) } },
    "proposal_list" => { args: nil, description: "lista as propostas de melhoria pendentes e o seu estado",
                         handler: ->(args) { run_proposal_list(args) } }
    }.freeze

  # Which tools a read-only session may still use.
  #
  # This is an ALLOWLIST, and that is the entire point. The gate used to be a
  # hardcoded `call[:name] == "memory_add"` in the job, which is a denylist of
  # one: every tool added afterwards is ALLOWED by default. That is not a
  # policy, it is a single name that happens to be spelled correctly today,
  # and it fails open the first time somebody adds a tool that writes.
  #
  # An allowlist fails the OTHER way on purpose -- a new tool is refused until
  # someone says it is safe -- which is the same direction BentoProfile
  # #read_only? already fails: a profile with no manifest is read-only rather
  # than writable. Both axes of refusal now agree, which is the property that
  # matters when a second creature appears and the manifest is missing.
  #
  # The classification must be EXHAUSTIVE, and that is enforced rather than
  # hoped for: spec/services/bento_tool_spec.rb fails if any tool in TOOLS is
  # unclassified. So adding a tool without deciding what class it is turns the
  # suite red instead of quietly granting permission.
  READ_ONLY_TOOLS = %w[
    world
    status
    files_in
    file_read
    file_find
    web_search
    music_list
  ].freeze

    # The contract handed to the model along with the world block so it knows the
    # full surface and the syntax, instead of guessing at what it may call.
    # `memory_add` stays in everyone's manifest. What changes for a profile that
    # is not Bento is the SIGNATURE, never the capability.
    #
    # `belief` and `self_save` are the private names of Bento's own memory layers
    # -- @belief and @self_save are how SHE and only she writes, and they are
    # named in SELF_INSTRUCTION, which is gated to her. Advertising them to every
    # profile handed a stranger her memory architecture for free: not her
    # contents, which RLS and BentoProfile have always held, but the shape of how
    # she is organised, which is enough to recognise.
    #
    # A generic profile does not need to know she named her layers. It needs a
    # pen without her handwriting on it. Same gesture as the living-layer fix:
    # close the name, not the person.
    #
    # The neutral call form is not a degraded one. `run_memory_add` resolves
    # `kind` as `args["kind"] == "self_save" ? :self_save : :belief`, so an absent
    # kind already defaults to :belief -- the neutral manifest advertises a call
    # the handler genuinely accepts, rather than a shape that would silently fail.
    #
    # These strings are PRESENTATION ONLY. `spec[:args]` and `spec[:description]`
    # are read at exactly one place, the manifest renderer below; `execute` calls
    # `handler.call(args.to_h)` off the parsed model output and never consults
    # them. So nothing about execution is gated here -- which is the point, and
    # also why TOOLS itself is left frozen and untouched.
    NEUTRAL_TOOL_TEXT = {
    "memory_add" => {
      args: '"text":"..."',
      description: "grava uma nota tua"
    }
    }.freeze

  # The tools a profile is offered, in its own vocabulary. Bento sees her own
  # markers; everyone else sees the neutral form of the same capability.
  def self.tool_text(name, spec)
    neutral = NEUTRAL_TOOL_TEXT[name]
    return [ spec[:args], spec[:description] ] if neutral.nil? || BentoProfile.current.bento?

    [ neutral[:args], neutral[:description] ]
  end

  def self.manifest
      lines = [
      "===== FERRAMENTAS — o que tens à mão =====\n",
      "Podes pedir execução com linhas na coluna 0 no fim da resposta:",
      "  @tool:nome",
      "  @tool:nome {\"chave\":\"valor\"}",
      "Disponíveis:"
    ]
    TOOLS.each do |name, spec|
      args, description = tool_text(name, spec)
      call = args ? "@tool:#{name} {#{args}}" : "@tool:#{name}"
      lines << "- #{call} — #{description}"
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
    # True when a tool may be refused by a read-only session.
    #
    # Unlisted tools count as writing, so a tool that exists but has not been
    # classified is DENIED. That is the whole safety property: `music_play` and
    # every tool not yet written are already covered by not appearing here,
    # rather than by somebody remembering to add them to a list of exceptions.
    def self.writing?(name)
      !READ_ONLY_TOOLS.include?(name.to_s)
    end

    # Whether the tool exists at all. Deliberately separate from `writing?`.
    #
    # `writing?` is fail-closed, so an unlisted name is `true` there. That is
    # right for the safety property and wrong for what she is told: an invented
    # tool reported as "this tool writes" sends her chasing a rule she never
    # broke, inside a context she cannot audit. "No such tool" and "that tool
    # writes" are two facts, so they are two questions.
    #
    # Refusal is unchanged -- an unknown tool is denied in both modes and no
    # handler runs. Only the diagnosis improves.
    def self.known?(name)
      TOOLS.key?(name.to_s)
    end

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

  def self.music_player
    @music_player ||= BentoTool::MusicPlayer.new
  end

  # Reset for tests. The player memoizes its client.
  def self.reset_music_player!
    @music_player = nil
  end

  def self.music_enabled?
    ENV["BENTO_MUSIC_ENABLED"].to_s != "0" && music_player.available?
  rescue BentoTool::MusicPlayer::PlayerUnavailable
    false
  end

  def self.run_music_list(args)
    return "música indisponível" unless music_enabled?

    tracks = music_player.list(args["filter"].to_s)
    return "a biblioteca está vazia" if tracks.empty?

    limit = 40
    shown = tracks.first(limit).map { |t| "· #{t}" }
    hidden = tracks.size - shown.size
    shown << "· (+#{hidden} mais)" if hidden.positive?
    shown.join("\n")
  rescue BentoTool::MusicPlayer::Rejected, BentoTool::MusicPlayer::PlayerUnavailable => e
    "música indisponível: #{e.message}"
  end

  def self.run_music_play(args)
    return "música desativada" unless music_enabled?

    outcome = music_player.play(args["track"].to_s)
    "· a tocar: #{outcome['track']}"
  rescue BentoTool::MusicPlayer::Rejected => e
    "não toquei: #{e.message}"
  rescue BentoTool::MusicPlayer::PlayerUnavailable => e
    "não consegui tocar: #{e.message}"
  end

  def self.run_music_stop(_args = {})
    return "música desativada" unless music_enabled?

    outcome = music_player.stop
    outcome["stopped"] ? "Parei a música." : "Não havia música minha a tocar."
  rescue BentoTool::MusicPlayer::PlayerUnavailable => e
    "não consegui parar: #{e.message}"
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

  # Her commitment, written before she speaks.
  #
  # Deliberately writes a NEW pending entry every call rather than updating
  # one: the falsifiability of the ledger comes from each prediction being
  # committed while it was still a prediction. Collapsing them into a running
  # note would let her revise the forecast after seeing the outcome, which
  # destroys the only property that makes the ledger worth reading.
  def self.run_consequence_write(args)
    said = args["said"].to_s.strip
    predicted = args["predicted"].to_s.strip

    if said.blank? || predicted.blank?
      return "recusado: preciso de 'said' e 'predicted'. escreve o que vais dizer e o que prevês que ele sinta."
    end

    entry = BentoConsequenceLedger.create!(
      said: said,
      predicted: predicted,
      shape: BentoConsequenceLedger.normalize_shape(args["shape"])
    )

    "compromisso registado (por verificar). responde agora — e depois pergunta-te se acertaste."
  end

  # Registers a proposal and stops there. Writes title/problem/change/evidence
  # under bento_proposals/ and touches nothing live: isolation, the gate, review
  # and the human door all run outside this handler, by hand.
  #
  # Raises on a refused proposal rather than returning a string, so a malformed
  # one is never filed half-formed. BentoTool.execute turns that into a named
  # failure she can see and own.
  def self.run_proposal_file(args)
    change_text = args["change"].to_s
    type = change_text.match?(/\A\s*diff\s+--git|---\s+\S/) ? "diff" : "spec"
    filed = BentoProposal.file(
      title: args["title"].to_s, problem: args["problem"].to_s,
      change: { type: type, text: change_text }, evidence: args["evidence"].to_s
    )
    filed[:created] ? "proposta registada: #{filed[:slug]} (estado: proposta)" : "proposta já existia: #{filed[:slug]}"
  rescue ArgumentError => e
    raise "proposta recusada: #{e.message}"
  end

  def self.run_proposal_list(_args)
    rows = BentoProposal.list
    return "sem propostas registadas" if rows.empty?

    rows.map { |row| "· #{row["slug"]} — #{row["title"]} (#{row["state"]})" }.join("\n")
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
    raise "arquivo de identidade recusado" if SACRED_FILES.include?(File.basename(real))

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
