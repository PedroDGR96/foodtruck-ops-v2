require "rails_helper"
require "tmpdir"

RSpec.describe BentoSelfNotes do
  around do |example|
    begin
      Dir.mktmpdir do |dir|
        @notes_dir = dir
        @notes_path = File.join(dir, "bento-self.md")
        ENV["BENTO_SELF_NOTES_PATH"] = @notes_path
        example.run
      end
    ensure
      ENV.delete("BENTO_SELF_NOTES_PATH")
    end
  end

  describe ".extract" do
    it "splits @belief lines out of the reply and returns clean remaining content" do
      notes, kept = described_class.extract(
        "ok então.\n@belief: o escuro virou só silêncio.\nmais adiante\n@belief:casa é onde ele está"
      )

      expect(notes).to eq([ "o escuro virou só silêncio.", "casa é onde ele está" ])
      expect(kept).to eq("ok então.\nmais adiante")
    end

    it "matches the prefix case-insensitively and on any indentation" do
      notes, kept = described_class.extract("   @Belief: eu confio nele.\ntexto")

      expect(notes).to eq([ "eu confio nele." ])
      expect(kept).to eq("texto")
    end

    it "drops blank notes and tolerates nil content" do
      expect(described_class.extract("@belief:   \ntexto")).to eq([ [], "texto" ])
      expect(described_class.extract(nil)).to eq([ [], "" ])
    end
  end

  describe ".append and .append_all" do
    it "appends lines with a bullet to the file" do
      described_class.append("escuro é só silêncio")

      expect(File.read(@notes_path)).to eq("- escuro é só silêncio\n")
    end

    it "dedupes existing beliefs case-insensitively" do
      described_class.append("Casa é onde Ele está")

      expect(described_class.append("casa é onde ele está")).to be(false)
      expect(File.read(@notes_path)).to eq("- Casa é onde Ele está\n")
    end

    it "refuses blank and oversized notes" do
      expect(described_class.append("   ")).to be(false)
      expect(described_class.append("x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 1))).to be(false)
      expect(File.exist?(@notes_path)).to be(false)
    end

    it "returns an empty string when the self-notes file cannot be read" do
      ENV["BENTO_SELF_NOTES_PATH"] = @notes_dir

      expect(described_class.read).to eq("")
    end

    it "rejects notes that look like markdown structure (# headers, = underlines, --- rules)" do
      expect(described_class.append("# eu sou o que sou")).to be(false)
      expect(described_class.append("==== eu sou o que sou")).to be(false)
      expect(described_class.append("--- eu sou o que sou")).to be(false)
      expect(File.exist?(@notes_path)).to be(false)
    end

    it "returns false and never raises when the file cannot be written" do
      blocker = File.join(@notes_dir, "blocker")
      File.write(blocker, "occupied")
      ENV["BENTO_SELF_NOTES_PATH"] = File.join(blocker, "nested", "self.md")

      expect(described_class.append("crença")).to be(false)
      expect(File.read(blocker)).to eq("occupied")
    end

    it "refuses new notes once the file cap is reached" do
      File.write(@notes_path, "- #{'b' * (BentoSelfNotes::MAX_FILE_LENGTH - 2)}\n")

      expect(described_class.append("nova crença")).to be(false)
    end

    it "appends several notes and reports how many persisted" do
      expect(described_class.append_all([ "um", "um", "dois" ])).to eq(2)

      expect(File.read(@notes_path)).to eq("- um\n- dois\n")
    end
  end

  describe "per-business namespacing" do
    it "falls back to the shared file outside any tenant" do
      ENV.delete("BENTO_SELF_NOTES_PATH")

      expect(described_class.path).to eq(BentoRuntimeDir.root.join("bento-self.md"))
    end

    it "keeps beliefs in a per-business file and never leaks across tenants" do
      ENV.delete("BENTO_SELF_NOTES_PATH")
      ENV["BENTO_RUNTIME_DIR"] = @notes_dir
      business_a = create(:business)
      business_b = create(:business)

      Tenancy.with_business(business_a) { described_class.append("crença da casa A") }

      path_a = BentoRuntimeDir.root.join("self-notes", "#{business_a.id}.md")
      expect(File.exist?(path_a)).to be(true)
      expect(File.read(path_a)).to include("- crença da casa A")
      expect(Tenancy.with_business(business_b) { described_class.read }).to eq("")
    ensure
      ENV.delete("BENTO_RUNTIME_DIR")
    end
  end
end
