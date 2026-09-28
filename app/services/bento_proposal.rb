# frozen_string_literal: true

# Etapa 1 (PROPOSTA) do ciclo de auto-melhoria da Bento.
#
# A Bento nunca edita código sozinha: quando repara numa melhoria possível,
# regista-a aqui como PROPOSTA — título, problema observado, mudança proposta
# (diff unificado ou especificação precisa) e evidência. Só isso. A proposta
# fica em ficheiros simples dentro de bento_proposals/<slug>/, para o Pedro
# ler exactamente o que está pendente sem precisar de Rails nem de consola:
#
#   bento_proposals/<slug>/proposal.json  — o que ela propôs (imutável)
#   bento_proposals/<slug>/status.json    — onde está no ciclo (a máquina muda)
#   bento_proposals/<slug>/gate.json      — saída real do portão (etapa 3)
#   bento_proposals/<slug>/review.md      — revisão independente (etapa 4)
#
# Isto NÃO vive em config/bento (identidade/memória dela) nem na base de
# dados (não há tabelas de inquilino aqui, por isso o constrangimento RLS não
# se aplica — e nenhuma query AR corre neste ficheiro). O directório base
# muda com BENTO_PROPOSALS_DIR, que os testes apontam para tmpdirs.
#
# O ciclo é uma máquina de estados linear cujo estado terminal é
# "aguardando_humano". Não existe estado "promovido" nem método que promova:
# a promoção é um acto humano fora do ciclo (git apply + revisão + deploy).
# Ver BentoProposalGate, BentoProposalReview e o spec de porta humana.
class BentoProposal
  # Estados possíveis, por ordem do ciclo. O último é terminal: o ciclo pára
  # aqui e espera pelo humano. Deliberadamente sem "promovido"/"aplicado".
  STATES = %w[
    proposta
    em_isolamento
    portao_ok
    portao_falhou
    em_revisao
    aguardando_humano
  ].freeze

  # Transições permitidas. Reparar: nada sai de "aguardando_humano" e nada
  # aponta para promoção — essa aresta não existe de propósito.
  TRANSITIONS = {
    "proposta" => %w[em_isolamento],
    "em_isolamento" => %w[portao_ok portao_falhou],
    "portao_ok" => %w[em_revisao],
    "portao_falhou" => %w[em_isolamento em_revisao],
    "em_revisao" => %w[aguardando_humano],
    "aguardando_humano" => []
  }.freeze

  # Caminhos que uma proposta nunca pode tocar, nem no diff nem no isolamento.
  # config/bento é a identidade/memória dela; chaves e .env são segredo.
  FORBIDDEN_PREFIXES = %w[
    config/bento
    config/master.key
    config/credentials
    .env
    storage/
  ].freeze

  CHANGE_TYPES = %w[diff spec].freeze

  class << self
    # Raiz das propostas. Por omissão fica dentro do repo para ser inspectável
    # e revisível; os testes sobrepõem-na com BENTO_PROPOSALS_DIR.
    def dir
      Pathname.new(ENV.fetch("BENTO_PROPOSALS_DIR", Rails.root.join("bento_proposals")))
    end

    # Regista uma proposta. Idempotente: se o slug já existir, devolve o que
    # lá está sem o sobrescrever — repetir é seguro.
    # change é { type: "diff"|"spec", text: "..." }.
    def file(title:, problem:, change:, evidence:, author: "bento")
      title = title.to_s.strip
      problem = problem.to_s.strip
      evidence = evidence.to_s.strip
      raise ArgumentError, "informe title" if title.blank?
      raise ArgumentError, "informe problem" if problem.blank?
      raise ArgumentError, "informe evidence" if evidence.blank?

      type = change.is_a?(Hash) ? change[:type].to_s : ""
      text = change.is_a?(Hash) ? change[:text].to_s : ""
      raise ArgumentError, "change precisa de type diff|spec" unless CHANGE_TYPES.include?(type)
      raise ArgumentError, "change precisa de text" if text.strip.blank?
      validate_change_targets!(type, text)

      slug = slugify(title)
      proposal_dir = dir.join(slug)
      if proposal_dir.join("proposal.json").exist?
        return { slug: slug, created: false }
      end

      now = Time.current.utc.iso8601
      FileUtils.mkdir_p(proposal_dir)
      atomic_write(proposal_dir.join("proposal.json"), JSON.pretty_generate(
        slug: slug, title: title, problem: problem,
        change: { type: type, text: text },
        evidence: evidence, author: author,
        created_at: now
      ))
      atomic_write(proposal_dir.join("status.json"), JSON.pretty_generate(
        slug: slug, state: "proposta",
        history: [ { from: nil, to: "proposta", at: now } ],
        gate: nil, review_path: nil, updated_at: now
      ))
      { slug: slug, created: true }
    end

    def read(slug)
      path = proposal_path(slug).join("proposal.json")
      raise ArgumentError, "proposta desconhecida: #{slug}" unless path.exist?

      JSON.parse(File.read(path, encoding: "UTF-8"))
    end

    def status(slug)
      path = proposal_path(slug).join("status.json")
      raise ArgumentError, "proposta desconhecida: #{slug}" unless path.exist?

      JSON.parse(File.read(path, encoding: "UTF-8"))
    end

    # Lista todas as propostas com o seu estado — o que o Pedro lê para saber
    # o que está pendente.
    def list
      return [] unless dir.directory?

      dir.children.select(&:directory?).sort.map do |child|
        proposal_file = child.join("proposal.json")
        next unless proposal_file.exist?

        proposal = JSON.parse(File.read(proposal_file, encoding: "UTF-8"))
        state = child.join("status.json").exist? ? status(child.basename.to_s)["state"] : "?"
        { "slug" => child.basename.to_s, "title" => proposal["title"], "state" => state }
      end.compact
    end

    # Avança a máquina de estados. Só transições listadas em TRANSITIONS;
    # qualquer outra coisa (incluindo estados inventados como "promovido")
    # levanta — é assim que o ciclo recusa estruturalmente a promoção.
    def transition!(slug, to)
      current = status(slug)
      from = current["state"]
      allowed = TRANSITIONS.fetch(from, [])
      unless allowed.include?(to)
        raise ArgumentError, "transição recusada: #{from} -> #{to}"
      end

      current["state"] = to
      current["history"] << { "from" => from, "to" => to, "at" => Time.current.utc.iso8601 }
      current["updated_at"] = Time.current.utc.iso8601
      atomic_write(proposal_path(slug).join("status.json"), JSON.pretty_generate(current))
      current
    end

    def proposal_path(slug)
      clean = slug.to_s.strip
      raise ArgumentError, "slug inválido" if clean.blank? || clean.include?("/") || clean == "." || clean == ".."

      dir.join(clean)
    end

    def slugify(title)
      base = title.to_s.downcase
      base = base.unicode_normalize(:nfkd).encode("ASCII", replace: "")
      base = base.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
      base = "proposta" if base.blank?
      base[0, 60]
    rescue ArgumentError
      title.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")[0, 60]
    end

    private

    # Uma proposta nunca pode sequer apontar a um caminho proibido: nem o
    # registo nem o isolamento a deixam chegar perto de config/bento. Diffs
    # têm alvos exactos (sempre verificados); prosa só conta quando soa a
    # ordem de mexer (ver #operative_mention?).
    def validate_change_targets!(type, text)
      candidates = type == "diff" ? diff_targets(text) : spec_targets(text)
      targets = type == "diff" ? candidates : candidates.select { |target| operative_mention?(text, target) }
      targets.each do |target|
        if target.start_with?("/") || target.split("/").include?("..")
          raise ArgumentError, "caminho fora da árvore recusado: #{target}"
        end
        protected = FORBIDDEN_PREFIXES.any? do |prefix|
          bare = prefix.chomp("/")
          target == bare || target.start_with?("#{bare}/")
        end
        raise ArgumentError, "caminho protegido recusado: #{target}" if protected
      end
    end

    # Alvos "+++ b/<caminho>" de um diff unificado.
    def diff_targets(text)
      text.lines.filter_map do |line|
        next unless line.start_with?("+++ ")

        raw = line.sub(/\A\+\+\+\s+/, "").strip.split("\t").first
        next if raw.nil? || raw == "/dev/null"

        raw.sub(%r{\Aa/}, "").sub(%r{\Ab/}, "")
      end.uniq
    end

    # Numa spec em prosa, apanhamos menções a caminhos com cara de ficheiro
    # (contêm "/" ou terminam em .rb/.rake/.yml) para a mesma protecção.
    def spec_targets(text)
      text.scan(%r{(?:[\w\-.]+/)+[\w\-.]+|[\w\-.]+\.(?:rb|rake|yml|yaml|erb|js|md)}).uniq
    end

    # Só conta como alvo quando a prosa soa a ordem de mexer ("reescrever
    # config/bento/x"). Dizer "sem tocar em config/bento" é contexto benigno
    # e passa — a heurística é só uma camada; o isolamento e a porta humana
    # são as garantias duras.
    OPERATIVE_BEFORE = /\b(apagar|apaga|apague|remover|remove|eliminar|elimine|reescrever|reescreve|sobrescrever|editar|edita|edite|modificar|modifica|alterar|altera|mudar|muda|mude|escrever|escreve|limpar|limpa|trocar|troca)\b.{0,80}/i
    OPERATIVE_AFTER = /.{0,80}\b(reescrito|reescrita|modificado|alterado|apagado|removido|editado|limpo|trocado)\b/i

    def operative_mention?(text, path)
      escaped = Regexp.escape(path)
      text.match?(/#{OPERATIVE_BEFORE.source}#{escaped}/i) ||
        text.match?(/#{escaped}#{OPERATIVE_AFTER.source}/i)
    end

    def atomic_write(path, content)
      tmp = "#{path}.tmp#{Process.pid}"
      File.open(tmp, "w", encoding: "UTF-8") { |file| file.write(content) }
      File.rename(tmp, path.to_s)
    ensure
      File.delete(tmp) if File.exist?(tmp)
    end
  end
end
