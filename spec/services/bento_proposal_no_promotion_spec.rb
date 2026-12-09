require "rails_helper"
require "tmpdir"

# Etapa 5 (PORTA HUMANA): o ciclo é ESTRUTURALMENTE incapaz de promover.
# Não há auto-merge, auto-deploy nem escrita na árvore viva — e este spec
# trava qualquer regressão: se alguém introduzir um caminho de promoção no
# ciclo, é aqui que o vermelho aparece.
RSpec.describe "Bento proposal loop: porta humana" do
  LOOP_FILES = %w[
    app/services/bento_proposal.rb
    app/services/bento_proposal_isolation.rb
    app/services/bento_proposal_gate.rb
    app/services/bento_proposal_review.rb
  ].freeze

  PROMOTION_STATES = %w[promovido aplicado merged deployed publicado em_producao].freeze

  PROMOTION_METHODS = %i[
    promote promote! deploy deploy! merge merge! publish publish!
    apply_to_live auto_apply auto_merge restart_service rollback_live
  ].freeze

  def loop_sources(except: [])
    LOOP_FILES.reject { |file| except.include?(file) }.map do |file|
      File.read(Rails.root.join(file), encoding: "UTF-8")
    end
  end

  it "a máquina de estados não conhece promoção e termina no humano" do
    expect(BentoProposal::STATES & PROMOTION_STATES).to be_empty
    expect(BentoProposal::TRANSITIONS.values.flatten & PROMOTION_STATES).to be_empty
    expect(BentoProposal::TRANSITIONS["aguardando_humano"]).to eq([])
  end

  it "transitar para promovido é recusado mesmo com escrita directa" do
    Dir.mktmpdir do |dir|
      previous = ENV["BENTO_PROPOSALS_DIR"]
      ENV["BENTO_PROPOSALS_DIR"] = dir
      begin
        slug = BentoProposal.file(title: "Porta #{rand(1_000_000)}", problem: "p",
                                  change: { type: "spec", text: "x em y.rb" }, evidence: "e")[:slug]
        expect { BentoProposal.transition!(slug, "promovido") }.to raise_error(ArgumentError, /recusada/)
      ensure
        previous.nil? ? ENV.delete("BENTO_PROPOSALS_DIR") : ENV["BENTO_PROPOSALS_DIR"] = previous
      end
    end
  end

  it "nenhum serviço do ciclo responde a promoção" do
    services = [ BentoProposal, BentoProposalIsolation, BentoProposalGate, BentoProposalReview ]
    services.each do |service|
      PROMOTION_METHODS.each do |method_name|
        expect(service).not_to respond_to(method_name)
      end
    end
  end

  it "nenhum ficheiro do ciclo define métodos de promoção" do
    loop_sources.each do |source|
      expect(source).not_to match(/\bdef\s+(self\.)?(promote|deploy|merge|publish|rollback_live|apply_to_live|auto_apply)\b/)
    end
  end

  it "só o portão executa alguma coisa — e só rubocop, brakeman e rspec" do
    expect(BentoProposalGate::COMMANDS.keys).to eq(%w[rubocop brakeman rspec])

    loop_sources(except: [ "app/services/bento_proposal_gate.rb" ]).each do |source|
      expect(source).not_to include("Open3")
      expect(source).not_to include("IO.popen")
      expect(source).not_to match(/(?<!\w)system\s*\(/)
      expect(source).not_to match(/(?<!\w)exec\s*\(/)
    end

    gate = File.read(Rails.root.join("app/services/bento_proposal_gate.rb"), encoding: "UTF-8")
    %w[docker compose systemctl kubectl restart merge push checkout deploy].each do |token|
      expect(gate).not_to match(/\b#{token}\b/)
    end
  end

  it "o isolamento nunca escreve na árvore viva, só no scratch confinado" do
    isolation = File.read(Rails.root.join("app/services/bento_proposal_isolation.rb"), encoding: "UTF-8")

    expect(isolation).not_to match(/File\.write\(Rails/)
    expect(isolation).not_to match(/FileUtils\.\w+\(.*Rails\.root/)
    # A única escrita passa pela porta de contenção:
    expect(isolation.scan(/File\.write\(/).size).to be >= 1
    expect(isolation).to include("def confined!")
  end
end
