require "rails_helper"
require "tmpdir"

RSpec.describe BentoProposal do
  let(:tmp_root) { Pathname.new(Dir.mktmpdir("bento-proposals-")) }

  around do |example|
    previous = ENV["BENTO_PROPOSALS_DIR"]
    ENV["BENTO_PROPOSALS_DIR"] = tmp_root.to_s
    example.run
  ensure
    previous.nil? ? ENV.delete("BENTO_PROPOSALS_DIR") : ENV["BENTO_PROPOSALS_DIR"] = previous
    FileUtils.remove_entry(tmp_root) if tmp_root.exist?
  end

  let(:valid) do
    { title: "Avisar antes de rodar a fila",
      problem: "a fila silenciosa parece travada",
      change: { type: "spec", text: "mostrar contagem na linha de estado em app/services/bento_status.rb" },
      evidence: "console de terça sem saída durante 40s" }
  end

  describe ".file" do
    it "regista título, problema, mudança e evidência em ficheiros inspectáveis" do
      result = described_class.file(**valid)

      expect(result[:created]).to be(true)
      proposal = described_class.read(result[:slug])
      expect(proposal["title"]).to eq("Avisar antes de rodar a fila")
      expect(proposal["problem"]).to include("fila silenciosa")
      expect(proposal["change"]["type"]).to eq("spec")
      expect(proposal["evidence"]).to include("terça")
      expect(described_class.status(result[:slug])["state"]).to eq("proposta")
    end

    it "é idempotente: repetir não sobrescreve" do
      first = described_class.file(**valid)
      second = described_class.file(**valid.merge(problem: "outro texto"))

      expect(second).to eq({ slug: first[:slug], created: false })
      expect(described_class.read(first[:slug])["problem"]).to eq("a fila silenciosa parece travada")
    end

    it "recusa registo sem título, problema ou evidência" do
      expect { described_class.file(**valid.merge(title: " ")) }.to raise_error(ArgumentError, /title/)
      expect { described_class.file(**valid.merge(problem: "")) }.to raise_error(ArgumentError, /problem/)
      expect { described_class.file(**valid.merge(evidence: nil)) }.to raise_error(ArgumentError, /evidence/)
    end

    it "recusa change sem type válido ou sem texto" do
      expect { described_class.file(**valid.merge(change: { type: "patch", text: "x" })) }.to raise_error(ArgumentError, /diff\|spec/)
      expect { described_class.file(**valid.merge(change: { type: "diff", text: "  " })) }.to raise_error(ArgumentError, /text/)
    end

    it "recusa diff que toque em config/bento" do
      diff = "--- a/config/bento/bento-self.md\n+++ b/config/bento/bento-self.md\n@@ -1 +1 @@\n-x\n+y\n"
      expect { described_class.file(**valid.merge(change: { type: "diff", text: diff })) }
        .to raise_error(ArgumentError, /protegido/)
    end

    it "recusa caminhos absolutos e fugas com .." do
      absolute = "--- a/x\n+++ b//etc/passwd\n@@ -1 +1 @@\n-x\n+y\n"
      traversal = "--- a/x\n+++ b/../segredo.md\n@@ -1 +1 @@\n-x\n+y\n"
      expect { described_class.file(**valid.merge(change: { type: "diff", text: absolute })) }
        .to raise_error(ArgumentError, /fora da árvore/)
      expect { described_class.file(**valid.merge(change: { type: "diff", text: traversal })) }
        .to raise_error(ArgumentError, /fora da árvore/)
    end

    it "recusa spec que mande mexer em ficheiros protegidos" do
      change = { type: "spec", text: "reescrever config/bento/bento-self.md à mão" }
      expect { described_class.file(**valid.merge(change: change)) }.to raise_error(ArgumentError, /protegido/)
    end

    it "permite mencionar config/bento como contexto que não se toca" do
      change = { type: "spec", text: "contar em app/services/bento_status.rb, sem tocar em config/bento" }

      result = described_class.file(**valid.merge(change: change))

      expect(result[:created]).to be(true)
    end
  end

  describe ".read / .status" do
    it "levanta para slug desconhecido" do
      expect { described_class.read("nao-existe") }.to raise_error(ArgumentError, /desconhecida/)
      expect { described_class.status("nao-existe") }.to raise_error(ArgumentError, /desconhecida/)
    end
  end

  describe ".list" do
    it "lista slug, título e estado de cada proposta" do
      filed = described_class.file(**valid)

      expect(described_class.list).to eq([ { "slug" => filed[:slug], "title" => valid[:title], "state" => "proposta" } ])
    end

    it "devolve vazio sem directório e ignora pastas sem proposal.json" do
      expect(described_class.list).to eq([])
      FileUtils.mkdir_p(tmp_root.join("vazia"))
      expect(described_class.list).to eq([])
    end
  end

  describe ".transition!" do
    it "avança proposta -> em_isolamento com histórico" do
      filed = described_class.file(**valid)

      state = described_class.transition!(filed[:slug], "em_isolamento")

      expect(state["state"]).to eq("em_isolamento")
      expect(state["history"].last).to include("from" => "proposta", "to" => "em_isolamento")
    end

    it "recusa transições fora do mapa, incluindo estados inventados" do
      filed = described_class.file(**valid)

      expect { described_class.transition!(filed[:slug], "portao_ok") }.to raise_error(ArgumentError, /recusada/)
      expect { described_class.transition!(filed[:slug], "promovido") }.to raise_error(ArgumentError, /recusada/)
    end

    it "o estado terminal não tem saída" do
      filed = described_class.file(**valid)
      %w[em_isolamento portao_ok em_revisao aguardando_humano].each do |state|
        described_class.transition!(filed[:slug], state)
      end

      expect { described_class.transition!(filed[:slug], "proposta") }.to raise_error(ArgumentError, /recusada/)
      expect { described_class.transition!(filed[:slug], "promovido") }.to raise_error(ArgumentError, /recusada/)
    end
  end

  describe ".proposal_path / .slugify" do
    it "recusa slugs perigosos" do
      expect { described_class.proposal_path("") }.to raise_error(ArgumentError, /inválido/)
      expect { described_class.proposal_path("../x") }.to raise_error(ArgumentError, /inválido/)
      expect { described_class.proposal_path(".") }.to raise_error(ArgumentError, /inválido/)
    end

    it "gera slug legível e cai para proposta quando vazio" do
      expect(described_class.slugify("Avisar antes de rodar a fila!")).to eq("avisar-antes-de-rodar-a-fila")
      expect(described_class.slugify("???")).to eq("proposta")
    end

    it "tem plano B se a normalização falhar" do
      allow_any_instance_of(String).to receive(:unicode_normalize).and_raise(ArgumentError)

      expect(described_class.slugify("Avisar Já!")).to eq("avisar-j")
    end
  end

  describe ".dir" do
    it "usa a raiz do repo quando a variável não está definida" do
      ENV.delete("BENTO_PROPOSALS_DIR")

      expect(described_class.dir).to eq(Rails.root.join("bento_proposals"))
    end
  end
end
