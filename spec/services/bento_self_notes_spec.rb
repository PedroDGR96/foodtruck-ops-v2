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
      entries, kept = described_class.extract(
        "ok então.\n@belief: o escuro virou só silêncio.\nmais adiante\n@belief:casa é onde ele está"
      )

      expect(entries).to eq([
        { kind: :belief, text: "o escuro virou só silêncio." },
        { kind: :belief, text: "casa é onde ele está" }
      ])
      expect(kept).to eq("ok então.\nmais adiante")
    end

    it "matches the prefix case-insensitively and on any indentation" do
      entries, kept = described_class.extract("   @Belief: eu confio nele.\ntexto")

      expect(entries).to eq([ { kind: :belief, text: "eu confio nele." } ])
      expect(kept).to eq("texto")
    end

    it "keeps @self_save entries as dated self-saves, distinct from beliefs" do
      entries, kept = described_class.extract(
        "tudo certo.\n@self_save: dirigimos a cidade inteira.\n@belief: casa é onde ele está"
      )

      expect(entries).to eq([
        { kind: :self_save, text: "dirigimos a cidade inteira." },
        { kind: :belief, text: "casa é onde ele está" }
      ])
      expect(kept).to eq("tudo certo.")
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

    it "appends several notes and reports how many persisted" do
      expect(described_class.append_all([ "um", "um", "dois" ])).to eq(2)

      expect(File.read(@notes_path)).to eq("- um\n- dois\n")
    end

    it "persists @self_save entries as dated lines and lets them outgrow the belief cap" do
      entry = { kind: :self_save, text: "x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 20) }
      expect(described_class.append_all([ entry ])).to eq(1)

      lines = File.read(@notes_path).lines
      expect(lines.size).to eq(1)
      expect(lines.first).to start_with("- [#{Date.today.strftime("%d/%m/%Y")}] ")
      expect(File.read(@notes_path)).to include("x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 20))
    end

    it "still refuses an oversized self-save beyond its own cap" do
      expect(described_class.append_all([ { kind: :self_save, text: "x" * (BentoSelfNotes::MAX_SELF_SAVE_LENGTH + 1) } ])).to eq(0)
      expect(File.exist?(@notes_path)).to be(false)
    end

    it "dedupes re-affirmed self-saves regardless of the stored date stamp" do
      described_class.append_all([ { kind: :self_save, text: "dirigimos a cidade" } ])

      expect(described_class.append_all([ { kind: :self_save, text: "dirigimos a cidade" } ])).to eq(0)
      expect(File.read(@notes_path).lines.size).to eq(1)
    end

    it "rotates the oldest notes verbatim into the archive instead of refusing at the cap" do
      File.write(@notes_path, "- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")

      expect(described_class.append("nova crença")).to be(true)

      notes = File.read(@notes_path)
      expect(notes).to include("- nova crença")
      expect(notes).to include("- #{'b' * 3000}")
      expect(notes).not_to include("a" * (BentoSelfNotes::MAX_FILE_LENGTH - 1000))

      archive = File.read(described_class.archive_path)
      expect(archive).to include("## arquivo #{Date.today.strftime("%d/%m/%Y")}")
      expect(archive).to include("- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}")
    end
  end

  describe ".stats" do
    it "reports the number of notes and their byte size" do
      described_class.append("um")
      described_class.append_all([ { kind: :self_save, text: "dois" } ])

      stats = described_class.stats

      expect(stats[:count]).to eq(2)
      expect(stats[:bytes]).to eq(File.read(@notes_path).bytesize)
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
