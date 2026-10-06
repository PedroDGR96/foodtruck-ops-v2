require "rails_helper"
require "tmpdir"

RSpec.describe BentoProposalIsolation do
  let(:proposals_root) { Pathname.new(Dir.mktmpdir("bento-proposals-")) }
  let(:scratch_root) { Pathname.new(Dir.mktmpdir("bento-scratch-")) }

  around do |example|
    previous_dir = ENV["BENTO_PROPOSALS_DIR"]
    previous_scratch = ENV["BENTO_PROPOSAL_SCRATCH_DIR"]
    ENV["BENTO_PROPOSALS_DIR"] = proposals_root.to_s
    ENV["BENTO_PROPOSAL_SCRATCH_DIR"] = scratch_root.to_s
    example.run
  ensure
    previous_dir.nil? ? ENV.delete("BENTO_PROPOSALS_DIR") : ENV["BENTO_PROPOSALS_DIR"] = previous_dir
    previous_scratch.nil? ? ENV.delete("BENTO_PROPOSAL_SCRATCH_DIR") : ENV["BENTO_PROPOSAL_SCRATCH_DIR"] = previous_scratch
    FileUtils.remove_entry(proposals_root) if proposals_root.exist?
    FileUtils.remove_entry(scratch_root) if scratch_root.exist?
  end

  let(:sample) { "spec/fixtures/bento_proposal_sample.txt" }
  let(:live_content) { File.read(Rails.root.join(sample), encoding: "UTF-8") }

  def file_proposal(change)
    BentoProposal.file(title: "Teste #{rand(1_000_000)}", problem: "problema",
                       change: change, evidence: "evidência")[:slug]
  end

  def modify_diff(from_line: "line two", to_line: "line TWO (proposta)")
    lines = live_content.lines.map { |line| line.chomp("\n") }
    idx = lines.index(from_line)
    raise "fixture mudou: #{from_line.inspect} fora do sítio" if idx.nil? || idx.zero? || idx == lines.size - 1
    <<~DIFF
      --- a/#{sample}
      +++ b/#{sample}
      @@ -#{idx},3 +#{idx},3 @@
       #{lines[idx - 1]}
      -#{from_line}
      +#{to_line}
       #{lines[idx + 1]}
    DIFF
  end

  describe ".materialize" do
    it "aplica um diff só dentro do scratch e deixa a árvore viva intacta" do
      slug = file_proposal({ type: "diff", text: modify_diff })

      result = described_class.materialize(slug)

      scratched = File.read(scratch_root.join(slug, sample), encoding: "UTF-8")
      expect(scratched).to include("line TWO (proposta)")
      expect(File.read(Rails.root.join(sample), encoding: "UTF-8")).to eq(live_content)
      expect(result[:files]).to include({ "path" => sample, "action" => "modificado" })
      expect(BentoProposal.status(slug)["state"]).to eq("em_isolamento")
    end

    it "materializa ficheiro novo sem tocar na árvore viva" do
      diff = "--- /dev/null\n+++ b/tmp/novo-da-proposta.txt\n@@ -0,0 +1 @@\n+olá do rascunho\n"
      slug = file_proposal({ type: "diff", text: diff })

      described_class.materialize(slug)

      expect(File.read(scratch_root.join(slug, "tmp/novo-da-proposta.txt"))).to eq("olá do rascunho\n")
      expect(Rails.root.join("tmp/novo-da-proposta.txt")).not_to exist
    end

    it "regista remoções para o humano em vez de apagar" do
      diff = "--- a/#{sample}\n+++ /dev/null\n@@ -1,1 +0,0 @@\n-line one\n"
      slug = file_proposal({ type: "diff", text: diff })

      result = described_class.materialize(slug)

      expect(result[:files]).to include({ "path" => sample, "action" => "remocao_para_humano" })
      expect(File.read(Rails.root.join(sample), encoding: "UTF-8")).to eq(live_content)
    end

    it "materializa spec como folha + cópias de leitura, sem código aplicado" do
      slug = file_proposal({ type: "spec", text: "rever o ritmo em #{sample} com calma" })

      result = described_class.materialize(slug)

      sheet = File.read(scratch_root.join(slug, "PROPOSTA.md"), encoding: "UTF-8")
      expect(sheet).to include("rever o ritmo")
      expect(File.read(scratch_root.join(slug, "contexto/#{sample}"))).to eq(live_content)
      expect(result[:files].first).to include("action" => "folha")
    end

    it "tolera a marca de fim-de-ficheiro sem newline" do
      lines = live_content.lines.map { |line| line.chomp("\n") }
      idx = lines.index("line two")
      diff = <<~DIFF
        --- a/#{sample}
        +++ b/#{sample}
        @@ -#{idx},3 +#{idx},3 @@
         #{lines[idx - 1]}
        -line two
        +line two (sem newline)
        \\ No newline at end of file
      DIFF
      slug = file_proposal({ type: "diff", text: diff })

      described_class.materialize(slug)

      expect(File.read(scratch_root.join(slug, sample))).to include("line two (sem newline)")
    end

    it "é idempotente: repetir limpa e recria o scratch" do
      slug = file_proposal({ type: "diff", text: modify_diff })
      described_class.materialize(slug)
      File.write(scratch_root.join(slug, "lixo.txt"), "lixo")

      BentoProposal.transition!(slug, "portao_falhou")
      described_class.materialize(slug)

      expect(scratch_root.join(slug, "lixo.txt")).not_to exist
      expect(BentoProposal.status(slug)["state"]).to eq("em_isolamento")
    end

    it "recusa materializar fora de proposta|portao_falhou" do
      slug = file_proposal({ type: "diff", text: modify_diff })
      described_class.materialize(slug)

      expect { described_class.materialize(slug) }.to raise_error(ArgumentError, /só se materializa/)
    end

    it "recusa diff sem ficheiros e diff obsoleto" do
      prose_slug = file_proposal({ type: "diff", text: "só palavras, sem cabeçalhos" })
      expect { described_class.materialize(prose_slug) }.to raise_error(ArgumentError, /sem ficheiros/)

      lines = live_content.lines.map { |line| line.chomp("\n") }
      stale = <<~DIFF
        --- a/#{sample}
        +++ b/#{sample}
        @@ -2,3 +2,3 @@
         #{lines[1]}
        -linha que não existe
        +x
         #{lines[3]}
      DIFF
      stale_slug = file_proposal({ type: "diff", text: stale })
      expect { described_class.materialize(stale_slug) }.to raise_error(ArgumentError, /não bate/)
    end

    it "o registo trava a fuga antes do isolamento, e o isolamento trava-a de novo" do
      evil = "--- /dev/null\n+++ b/../../fora.txt\n@@ -0,0 +1 @@\n+mal\n"

      # O registo recusa o ".." logo à entrada; nada chega ao scratch.
      expect do
        file_proposal({ type: "diff", text: evil })
      end.to raise_error(ArgumentError, /fora da árvore/)
      expect(Rails.root.join("fora.txt")).not_to exist
    end
  end

  describe "contenção" do
    it "usa tmp/bento_proposal_scratch quando a variável não está definida" do
      ENV.delete("BENTO_PROPOSAL_SCRATCH_DIR")

      expect(described_class.scratch_root).to eq(Rails.root.join("tmp/bento_proposal_scratch"))
    end

    it "a única porta de escrita recusa vazio, absoluto, fuga e a própria raiz" do
      scratch = scratch_root.join("confinamento")
      FileUtils.mkdir_p(scratch)

      expect { described_class.send(:confined!, scratch, "  ") }.to raise_error(ArgumentError, /vazio/)
      expect { described_class.send(:confined!, scratch, "/etc/passwd") }.to raise_error(ArgumentError, /absoluto/)
      expect { described_class.send(:confined!, scratch, "../fora") }.to raise_error(ArgumentError, /fuga/)
      expect { described_class.send(:confined!, scratch, ".") }.to raise_error(ArgumentError, /fuga/)
      expect(described_class.send(:confined!, scratch, "dentro/ok.txt").to_s)
        .to eq(scratch.join("dentro/ok.txt").cleanpath.to_s)
    end

    it "cabeçalho de hunk inválido é recusado com erro claro" do
      expect { described_class.send(:hunk_start, "@@ sem números @@") }.to raise_error(ArgumentError, /hunk/)
    end

    it "o aplicador recusa contexto que não bate e linhas inválidas" do
      good_hunk = { header: "@@ -1,2 +1,2 @@", lines: [ " ZZZ" ] }
      bad_hunk = { header: "@@ -1,1 +1,1 @@", lines: [ "?boom" ] }

      expect { described_class.send(:apply_hunks, "a\nb\n", [ good_hunk ]) }.to raise_error(ArgumentError, /não bate/)
      expect { described_class.send(:apply_hunks, "a\n", [ bad_hunk ]) }.to raise_error(ArgumentError, /inválida/)
    end
  end
end
