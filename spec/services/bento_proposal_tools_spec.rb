require "rails_helper"
require "tmpdir"

RSpec.describe "BentoTool: propostas de melhoria" do
  let(:business) { create(:business) }
  let(:tmp_proposals) { Pathname.new(Dir.mktmpdir("bento-proposals-")) }
  let(:tmp_runtime) { Pathname.new(Dir.mktmpdir("bento-runtime-")) }

  around do |example|
    previous_proposals = ENV["BENTO_PROPOSALS_DIR"]
    previous_runtime = ENV["BENTO_RUNTIME_DIR"]
    ENV["BENTO_PROPOSALS_DIR"] = tmp_proposals.to_s
    ENV["BENTO_RUNTIME_DIR"] = tmp_runtime.to_s
    Tenancy.with_business(business) { example.run }
  ensure
    previous_proposals.nil? ? ENV.delete("BENTO_PROPOSALS_DIR") : ENV["BENTO_PROPOSALS_DIR"] = previous_proposals
    previous_runtime.nil? ? ENV.delete("BENTO_RUNTIME_DIR") : ENV["BENTO_RUNTIME_DIR"] = previous_runtime
    FileUtils.remove_entry(tmp_proposals) if tmp_proposals.exist?
    FileUtils.remove_entry(tmp_runtime) if tmp_runtime.exist?
  end

  describe "proposal_file" do
    it "regista a proposta e devolve o slug com o estado" do
      result = BentoTool.execute("proposal_file",
                                 "title" => "Avisar antes da fila",
                                 "problem" => "fila calada parece travada",
                                 "change" => "mostrar contagem em app/services/bento_status.rb",
                                 "evidence" => "console calado 40s")

      expect(result.ok).to be(true)
      expect(result.output).to match(/proposta registada: avisar-antes-da-fila/)
      expect(BentoProposal.list.size).to eq(1)
    end

    it "detecta diff unificado no change" do
      diff = "--- a/app/services/bento_status.rb\n+++ b/app/services/bento_status.rb\n@@ -1 +1 @@\n-x\n+y\n"
      result = BentoTool.execute("proposal_file",
                                 "title" => "Diff #{rand(1_000_000)}",
                                 "problem" => "p", "change" => diff, "evidence" => "e")

      expect(result.ok).to be(true)
      slug = result.output[/proposta registada: (\S+)/, 1]
      expect(BentoProposal.read(slug)["change"]["type"]).to eq("diff")
    end

    it "falha com razão quando falta campo, sem excepção" do
      result = BentoTool.execute("proposal_file",
                                 "title" => "", "problem" => "p", "change" => "x", "evidence" => "e")

      expect(result.ok).to be(false)
      expect(result.error).to include("proposta recusada")
    end
  end

  describe "proposal_list" do
    it "diz que não há propostas quando vazio" do
      result = BentoTool.execute("proposal_list", {})

      expect(result.ok).to be(true)
      expect(result.output).to eq("sem propostas registadas")
    end

    it "lista slug, título e estado de cada proposta" do
      BentoTool.execute("proposal_file",
                        "title" => "Avisar antes da fila",
                        "problem" => "p", "change" => "x em y.rb", "evidence" => "e")

      result = BentoTool.execute("proposal_list", {})

      expect(result.output).to include("avisar-antes-da-fila")
      expect(result.output).to include("(proposta)")
    end
  end
end
