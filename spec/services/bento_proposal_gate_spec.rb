require "rails_helper"
require "tmpdir"

RSpec.describe BentoProposalGate do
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

  def filed_slug
    BentoProposal.file(title: "Portão #{rand(1_000_000)}", problem: "problema",
                       change: { type: "spec", text: "rever app/services/bento_status.rb" },
                       evidence: "evidência")[:slug]
  end

  def isolated_slug
    slug = filed_slug
    BentoProposalIsolation.materialize(slug)
    slug
  end

  def green_runner
    ->(cmd) { { status: 0, output: "#{cmd}: tudo verde" } }
  end

  describe ".run" do
    it "com tudo verde e cobertura >= 95 avança para portao_ok com a saída real" do
      slug = isolated_slug
      allow(described_class).to receive(:read_coverage).and_return(96.5)

      gate = described_class.run(slug, runner: green_runner)

      expect(gate["passed"]).to be(true)
      expect(gate["coverage"]).to eq(96.5)
      expect(gate["results"].map { |result| result["name"] }).to eq(%w[rubocop brakeman rspec])
      expect(gate["results"].first["output_tail"]).to include("tudo verde")
      expect(BentoProposal.status(slug)["state"]).to eq("portao_ok")
      persisted = JSON.parse(File.read(BentoProposal.proposal_path(slug).join("gate.json")))
      expect(persisted["passed"]).to be(true)
    end

    it "com rubocop vermelho chumba para portao_falhou sem exigir cobertura" do
      slug = isolated_slug
      runner = ->(cmd) do
        cmd.include?("rubocop") ? { status: 1, output: "1 offense detected" } : { status: 0, output: "ok" }
      end

      gate = described_class.run(slug, runner: runner)

      expect(gate["passed"]).to be(false)
      expect(gate["coverage"]).to be_nil
      expect(BentoProposal.status(slug)["state"]).to eq("portao_falhou")
    end

    it "com cobertura abaixo de 95 chumba mesmo com tudo verde" do
      slug = isolated_slug
      allow(described_class).to receive(:read_coverage).and_return(94.9)

      gate = described_class.run(slug, runner: green_runner)

      expect(gate["passed"]).to be(false)
      expect(BentoProposal.status(slug)["state"]).to eq("portao_falhou")
    end

    it "recusa correr fora de em_isolamento" do
      slug = filed_slug

      expect { described_class.run(slug, runner: green_runner) }.to raise_error(ArgumentError, /em_isolamento/)
    end
  end

  describe "real_runner" do
    it "executa mesmo o comando e regista saída e saída-estado" do
      record = described_class.send(:real_runner, "true")

      expect(record[:status]).to eq(0)
    end
  end

  describe ".read_coverage" do    it "devolve nil sem .last_run.json e nil com JSON partido" do
      fake_root = Pathname.new(Dir.mktmpdir("sem-cobertura-"))
      allow(Rails).to receive(:root).and_return(fake_root)
      expect(described_class.read_coverage).to be_nil

      FileUtils.mkdir_p(fake_root.join("coverage"))
      File.write(fake_root.join("coverage/.last_run.json"), "{partido")
      expect(described_class.read_coverage).to be_nil

      File.write(fake_root.join("coverage/.last_run.json"), '{"result":{"line":97.2}}')
      expect(described_class.read_coverage).to eq(97.2)
    ensure
      FileUtils.remove_entry(fake_root) if fake_root&.exist?
    end
  end

  describe ".coverage_minimum_from_repo" do
    it "lê o mínimo do .simplecov do repo sem o enfraquecer" do
      expect(described_class.coverage_minimum_from_repo).to eq(95.0)
    end
  end

  describe "COMMANDS" do
    it "só corre a barra existente: rubocop, brakeman e rspec" do
      expect(described_class::COMMANDS.keys).to eq(%w[rubocop brakeman rspec])
      expect(described_class::COMMANDS["rubocop"]).to include("bundle exec rubocop")
      expect(described_class::COMMANDS["brakeman"]).to include("brakeman --no-pager")
      expect(described_class::COMMANDS["rspec"]).to include("bundle exec rspec")
    end
  end
end
