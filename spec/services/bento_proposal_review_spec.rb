require "rails_helper"
require "tmpdir"

RSpec.describe BentoProposalReview do
  let(:tmp_root) { Pathname.new(Dir.mktmpdir("bento-proposals-")) }
  let(:tmp_scratch) { Pathname.new(Dir.mktmpdir("bento-scratch-")) }

  around do |example|
    previous_dir = ENV["BENTO_PROPOSALS_DIR"]
    previous_scratch = ENV["BENTO_PROPOSAL_SCRATCH_DIR"]
    ENV["BENTO_PROPOSALS_DIR"] = tmp_root.to_s
    ENV["BENTO_PROPOSAL_SCRATCH_DIR"] = tmp_scratch.to_s
    example.run
  ensure
    previous_dir.nil? ? ENV.delete("BENTO_PROPOSALS_DIR") : ENV["BENTO_PROPOSALS_DIR"] = previous_dir
    previous_scratch.nil? ? ENV.delete("BENTO_PROPOSAL_SCRATCH_DIR") : ENV["BENTO_PROPOSAL_SCRATCH_DIR"] = previous_scratch
    FileUtils.remove_entry(tmp_root) if tmp_root.exist?
    FileUtils.remove_entry(tmp_scratch) if tmp_scratch.exist?
  end

  def gated_slug(passed: true)
    slug = BentoProposal.file(title: "Revisão #{rand(1_000_000)}", problem: "a fila parece travada",
                              change: { type: "spec", text: "mostrar contagem em app/services/bento_status.rb" },
                              evidence: "console calado 40s")[:slug]
    BentoProposalIsolation.materialize(slug)
    runner = ->(_cmd) { { status: 0, output: "verde" } }
    allow(BentoProposalGate).to receive(:read_coverage).and_return(passed ? 96.0 : 80.0)
    BentoProposalGate.run(slug, runner: runner)
    slug
  end

  describe ".render" do
    it "emite review.md no estilo dos artefactos e avança para em_revisao" do
      slug = gated_slug

      result = described_class.render(slug)

      body = File.read(result[:review], encoding: "UTF-8")
      expect(body).to include("kind: review")
      expect(body).to include("## Âmbito e veredito")
      expect(body).to include("pronta para o humano decidir")
      expect(body).to include("| rubocop |")
      expect(body).to include("mostrar contagem")
      expect(BentoProposal.status(slug)["state"]).to eq("em_revisao")
    end

    it "revê também portão chumbado, com veredito honesto" do
      slug = gated_slug(passed: false)

      described_class.render(slug)
      body = File.read(BentoProposal.proposal_path(slug).join("review.md"), encoding: "UTF-8")

      expect(body).to include("chumbada no portão")
      expect(BentoProposal.status(slug)["state"]).to eq("em_revisao")
    end

    it "não toca em proposal.json nem gate.json: revisão é um passo separado" do
      slug = gated_slug
      before_proposal = File.read(BentoProposal.proposal_path(slug).join("proposal.json"))
      before_gate = File.read(BentoProposal.proposal_path(slug).join("gate.json"))

      described_class.render(slug)

      expect(File.read(BentoProposal.proposal_path(slug).join("proposal.json"))).to eq(before_proposal)
      expect(File.read(BentoProposal.proposal_path(slug).join("gate.json"))).to eq(before_gate)
    end

    it "recusa rever sem veredito do portão e fora de portao_*" do
      slug = BentoProposal.file(title: "Sem portão #{rand(1_000_000)}", problem: "p",
                                change: { type: "spec", text: "x em y.rb" }, evidence: "e")[:slug]
      expect { described_class.render(slug) }.to raise_error(ArgumentError, /portao_ok\|portao_falhou/)
    end
  end

  describe ".request_human" do
    it "entrega ao humano só com revisão escrita e pára o ciclo" do
      slug = gated_slug
      described_class.render(slug)

      result = described_class.request_human(slug)

      expect(result[:state]).to eq("aguardando_humano")
      expect(BentoProposal.status(slug)["state"]).to eq("aguardando_humano")
    end

    it "recusa entregar sem revisão e fora de em_revisao" do
      slug = gated_slug
      expect { described_class.request_human(slug) }.to raise_error(ArgumentError, /em_revisao/)

      described_class.render(slug)
      File.delete(BentoProposal.proposal_path(slug).join("review.md"))
      expect { described_class.request_human(slug) }.to raise_error(ArgumentError, /render primeiro/)
    end
  end
end
