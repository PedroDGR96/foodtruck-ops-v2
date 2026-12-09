# frozen_string_literal: true

# Etapa 2 (ISOLAMENTO) do ciclo de auto-melhoria da Bento.
#
# Uma proposta materializa-se SÓ dentro de um rascunho descartável — nunca na
# árvore viva. Este serviço é a única coisa que sabe transformar um diff numa
# árvore de ficheiros, e a única raiz onde escreve é o scratch:
#
#   tmp/bento_proposal_scratch/<slug>/...   (sobreponível com BENTO_PROPOSAL_SCRATCH_DIR)
#
# É estruturalmente impossível uma proposta mutar a produção por acidente:
# cada escrita passa por #confined!, que resolve o caminho e recusa tudo o
# que não fique estritamente dentro do scratch do slug. A árvore viva é lida
# (File.read) para copiar o original antes de aplicar o patch — nunca escrita.
# Os derivados ficam em tmp/ (gitignored), nunca em config/bento.
#
# Idempotente: cada corrida limpa e recria o scratch do slug.
# Formatos: diff unificado (ficheiros novos e modificações; remoções ficam
# registadas no manifesto para o humano tratar) e spec em prosa (o scratch
# recebe PROPOSTA.md + cópias de contexto, sem código aplicado).
class BentoProposalIsolation
  MANIFEST = "manifest.json"
  PROPOSAL_SHEET = "PROPOSTA.md"

  class << self
    def scratch_root
      Pathname.new(ENV.fetch("BENTO_PROPOSAL_SCRATCH_DIR", Rails.root.join("tmp/bento_proposal_scratch")))
    end

    # Materializa a proposta no scratch e avança proposta -> em_isolamento
    # (ou portao_falhou -> em_isolamento, para repetir depois de um chumbo).
    # Devolve { slug:, scratch:, files: }.
    def materialize(slug)
      proposal = BentoProposal.read(slug)
      state = BentoProposal.status(slug)["state"]
      unless %w[proposta portao_falhou].include?(state)
        raise ArgumentError, "só se materializa a partir de proposta|portao_falhou (está #{state})"
      end

      scratch = scratch_root.join(slug)
      FileUtils.rm_rf(scratch)
      FileUtils.mkdir_p(scratch)

      change = proposal["change"] || {}
      files = change["type"] == "diff" ? apply_diff(scratch, change["text"].to_s) : apply_spec(scratch, proposal, change["text"].to_s)

      manifest = { "slug" => slug, "files" => files, "at" => Time.current.utc.iso8601 }
      File.write(scratch.join(MANIFEST).to_s, JSON.pretty_generate(manifest))
      BentoProposal.transition!(slug, "em_isolamento")
      { slug: slug, scratch: scratch.to_s, files: files }
    end

    private

    # A única porta de escrita do ciclo: resolve rel contra o scratch do slug
    # e recusa tudo o que escape (absolutos, "..", links que saiam da raiz).
    # Devolve o Pathname confinado. Não há outro File.write neste serviço.
    def confined!(scratch, rel)
      clean = rel.to_s.strip
      raise ArgumentError, "alvo vazio recusado" if clean.blank?
      raise ArgumentError, "alvo absoluto recusado: #{rel}" if Pathname.new(clean).absolute?

      expanded = (Pathname.new(scratch.to_s) + clean).cleanpath.to_s
      base = Pathname.new(scratch.to_s).cleanpath.to_s
      unless expanded == base || expanded.start_with?("#{base}/")
        raise ArgumentError, "fuga do rascunho recusada: #{rel}"
      end
      raise ArgumentError, "fuga do rascunho recusada: #{rel}" if expanded == base

      Pathname.new(expanded)
    end

    # Aplica um diff unificado sobre CÓPIAS dos ficheiros lidos da árvore
    # viva. A árvore viva nunca é escrita — só File.read.
    def apply_diff(scratch, text)
      file_diffs = parse_unified_diff(text)
      raise ArgumentError, "diff sem ficheiros reconhecíveis" if file_diffs.empty?

      touched = []
      file_diffs.each do |file_diff|
        target = file_diff[:target]
        dest = confined!(scratch, target)
        if file_diff[:deleted]
          touched << { "path" => target, "action" => "remocao_para_humano" }
          next
        end
        original = file_diff[:new_file] ? "" : read_live_file(target)
        patched = apply_hunks(original, file_diff[:hunks])
        FileUtils.mkdir_p(dest.dirname)
        File.write(dest.to_s, patched)
        touched << { "path" => target, "action" => file_diff[:new_file] ? "criado" : "modificado" }
      end
      touched
    end

    # Spec em prosa: nada é aplicado. O scratch recebe a folha da proposta e
    # cópias de leitura dos ficheiros mencionados, para o humano (ou o portão
    # estático) ver o contexto exacto.
    def apply_spec(scratch, proposal, text)
      sheet = confined!(scratch, PROPOSAL_SHEET)
      File.write(sheet.to_s, <<~SHEET)
        # PROPOSTA #{proposal["slug"]}: #{proposal["title"]}

        Problema: #{proposal["problem"]}

        Evidência: #{proposal["evidence"]}

        --- especificação ---
        #{text}
      SHEET
      touched = [ { "path" => PROPOSAL_SHEET, "action" => "folha" } ]
      # Cópias de leitura dos ficheiros mencionados. Sem resgate silencioso:
      # se o confinamento recusar, a materialização pára com erro claro em
      # vez de fingir que correu.
      BentoProposal.send(:spec_targets, text).each do |mentioned|
        live = Rails.root.join(mentioned)
        next unless live.file?

        dest = confined!(scratch, "contexto/#{mentioned}")
        FileUtils.mkdir_p(dest.dirname)
        File.write(dest.to_s, File.read(live.to_s, encoding: "UTF-8"))
        touched << { "path" => "contexto/#{mentioned}", "action" => "copia_leitura" }
      end
      touched
    end

    # Só lê. Se o ficheiro não existir na árvore viva e não for ficheiro novo,
    # o diff está obsoleto e a materialização pára com erro claro.
    def read_live_file(target)
      live = Rails.root.join(target)
      raise ArgumentError, "alvo inexistente na árvore viva: #{target}" unless live.file?

      File.read(live.to_s, encoding: "UTF-8")
    end

    # Parser mínimo de diff unificado: cabeçalhos ---/+++ e hunks @@.
    # Percebe ficheiros novos (--- /dev/null) e remoções (+++ /dev/null).
    def parse_unified_diff(text)
      files = []
      current = nil
      text.each_line do |line|
        if line.start_with?("--- ")
          old = line.sub(/\A---\s+/, "").strip.split("\t").first
          current = { old: old, new: nil, hunks: [] }
          files << current
        elsif line.start_with?("+++ ") && current && current[:new].nil?
          new = line.sub(/\A\+\+\+\s+/, "").strip.split("\t").first
          current[:new] = new
          current[:target] = strip_prefix(new)
          current[:new_file] = current[:old] == "/dev/null"
          current[:deleted] = new == "/dev/null"
          current[:target] = strip_prefix(current[:old]) if current[:deleted]
        elsif line.start_with?("@@") && current
          current[:hunks] << { header: line, lines: [] }
        elsif current && current[:hunks].any? && line.match?(/\A[ +-\\]/)
          current[:hunks].last[:lines] << line.chomp("\n")
        end
      end
      files.select { |file| file[:new] }
    end

    def strip_prefix(path)
      path.to_s.sub(%r{\Aa/}, "").sub(%r{\Ab/}, "")
    end

    # Aplica hunks com contexto: " " tem de bater, "-" remove, "+" insere.
    def apply_hunks(original, hunks)
      result = original.empty? ? [] : original.lines.map { |line| line.chomp("\n") }
      offset = 0
      hunks.each do |hunk|
        start = hunk_start(hunk[:header]) + offset
        cursor = start
        hunk[:lines].each do |line|
          kind = line[0]
          body = line[1..] || ""
          case kind
          when " "
            unless result[cursor] == body
              raise ArgumentError, "contexto do diff não bate na linha #{cursor + 1}"
            end
            cursor += 1
          when "-"
            unless result[cursor] == body
              raise ArgumentError, "remoção do diff não bate na linha #{cursor + 1}"
            end
            result.delete_at(cursor)
            offset -= 1
          when "+"
            result.insert(cursor, body)
            cursor += 1
            offset += 1
          when "\\"
            next
          else
            raise ArgumentError, "linha de diff inválida: #{line.inspect[0, 80]}"
          end
        end
      end
      result.empty? ? "" : "#{result.join("\n")}\n"
    end

    def hunk_start(header)
      match = header.match(/\+(\d+)/)
      raise ArgumentError, "cabeçalho de hunk inválido: #{header[0, 60]}" unless match

      match[1].to_i - 1
    end
  end
end
