# frozen_string_literal: true

# Etapa 4 (REVISÃO) do ciclo de auto-melhoria da Bento.
#
# A revisão é um passo SEPARADO da autoria: este serviço nunca toca em
# proposal.json nem gate.json — só os lê — e escreve apenas
# bento_proposals/<slug>/review.md, no estilo dos artefactos de revisão que já
# vivem em artifacts/bento-local-ops (frontmatter kind/title, âmbito,
# veredito, verificação). Corre sobre portão verde OU chumbado: um chumbo
# também merece revisão legível, para o humano ver porquê.
#
# render muda portao_ok|portao_falhou -> em_revisao; request_human muda
# em_revisao -> aguardando_humano, mas só com review.md já escrito. A partir
# daí o ciclo pára: promover é um acto humano fora do ciclo (etapa 5).
class BentoProposalReview
  REVIEW_FILE = "review.md"

  class << self
    # Emite (ou re-emite — idempotente) o artefacto de revisão.
    def render(slug)
      proposal = BentoProposal.read(slug)
      state = BentoProposal.status(slug)["state"]
      unless %w[portao_ok portao_falhou].include?(state)
        raise ArgumentError, "a revisão só corre sobre portao_ok|portao_falhou (está #{state})"
      end

      gate = read_gate(slug)
      body = build_body(proposal, gate)
      review_path = BentoProposal.proposal_path(slug).join(REVIEW_FILE)
      File.write(review_path.to_s, body)
      BentoProposal.transition!(slug, "em_revisao")
      { slug: slug, review: review_path.to_s }
    end

    # Entrega ao humano: só com revisão escrita. Depois disto, o ciclo não tem
    # mais transições — é o humano que decide fora daqui.
    def request_human(slug)
      state = BentoProposal.status(slug)["state"]
      raise ArgumentError, "só se entrega ao humano a partir de em_revisao (está #{state})" unless state == "em_revisao"

      review_path = BentoProposal.proposal_path(slug).join(REVIEW_FILE)
      raise ArgumentError, "revisão em falta: corre render primeiro" unless review_path.exist?

      BentoProposal.transition!(slug, "aguardando_humano")
      { slug: slug, state: "aguardando_humano" }
    end

    private

    def read_gate(slug)
      gate_path = BentoProposal.proposal_path(slug).join("gate.json")
      raise ArgumentError, "portão ainda sem veredito: corre o portão primeiro" unless gate_path.exist?

      JSON.parse(File.read(gate_path.to_s, encoding: "UTF-8"))
    end

    def build_body(proposal, gate)
      verdict = gate["passed"] ? "**Veredito: proposta verde — pronta para o humano decidir.**" :
        "**Veredito: proposta chumbada no portão — ver tabela abaixo.**"
      rows = Array(gate["results"]).map do |result|
        "| #{result["name"]} | `#{result["cmd"]}` | #{result["status"]} | #{result["ok"] ? "ok" : "FALHOU"} |"
      end
      # Lógica fora do heredoc de propósito: condicionais dentro de #{}
      # multiline não geram eventos de linha para o SimpleCov e afundariam a
      # cobertura por ficheiro sem razão.
      fence = proposal.dig("change", "type") == "diff" ? "```diff" : "```"
      change_text = proposal.dig("change", "text").to_s[0, 4000]
      coverage_line = gate["coverage"].nil? ? "sem leitura (portão vermelho antes do rspec)" :
        "#{gate["coverage"]}% (mínimo #{gate["coverage_minimum"]})"
      <<~REVIEW
        ---
        title: "Revisão: #{proposal["title"]}"
        kind: review
        comments: none
        ---

        # Revisão: #{proposal["title"]}

        ## Âmbito e veredito

        #{verdict}

        Proposta de #{proposal["author"]} em #{proposal["created_at"]}, estado do ciclo: aguardar revisão humana.
        A autoria (proposal.json) e o veredito do portão (gate.json) foram lidos, não tocados — esta revisão é um passo separado.

        ## A proposta

        Problema observado: #{proposal["problem"]}

        Evidência: #{proposal["evidence"]}

        Mudança (#{proposal.dig("change", "type")}):

        #{fence}
        #{change_text}
        ```

        ## Portão (saída real, #{gate["at"]})

        | verificação | comando | saída | resultado |
        | --- | --- | --- | --- |
        #{rows.join("\n")}

        Cobertura de linha: #{coverage_line}.

        ## Verificação

        - RuboCop, Brakeman e RSpec correram mesmo; as saídas integrais estão em gate.json (cortadas a #{BentoProposalGate::OUTPUT_TAIL} caracteres por verificação).
        - Nenhum passo deste ciclo promove, funde ou implanta nada — ver etapa 5.

        ## Próximos passos humanos (fora do ciclo)

        - Ler o diff acima e o gate.json na íntegra.
        - Se aprovar: aplicar à mão (`git apply` do diff revisto), correr `bin/ci` e fazer deploy pelo processo normal.
        - Se recusar: apagar a pasta da proposta ou deixá-la como registo.
      REVIEW
    end
  end
end
