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
      parsed = described_class.extract(
        "ok então.\n@belief: o escuro virou só silêncio.\nmais adiante\n@belief:casa é onde ele está"
      )

      expect(parsed[:entries]).to eq([
        { kind: :belief, text: "o escuro virou só silêncio." },
        { kind: :belief, text: "casa é onde ele está" }
      ])
      expect(parsed[:kept]).to eq("ok então.\nmais adiante")
      expect(parsed[:rejected]).to be_empty
    end

    it "matches the prefix case-insensitively and on any indentation" do
      parsed = described_class.extract("   @Belief: eu confio nele.\ntexto")

      expect(parsed[:entries]).to eq([ { kind: :belief, text: "eu confio nele." } ])
      expect(parsed[:kept]).to eq("texto")
    end

    it "keeps @self_save entries as dated self-saves, distinct from beliefs" do
      parsed = described_class.extract(
        "tudo certo.\n@self_save: dirigimos a cidade inteira.\n@belief: casa é onde ele está"
      )

      expect(parsed[:entries]).to eq([
        { kind: :self_save, text: "dirigimos a cidade inteira." },
        { kind: :belief, text: "casa é onde ele está" }
      ])
      expect(parsed[:kept]).to eq("tudo certo.")
    end

    it "never drops a marker silently: blank notes are reported with their reason, not vanished" do
      parsed = described_class.extract("@belief:   \ntexto")

      expect(parsed[:entries]).to eq([])
      expect(parsed[:kept]).to eq("texto")
      expect(parsed[:rejected]).to eq([ { kind: :belief, text: "", reason: :blank } ])
    end

    it "tolerates nil content" do
      expect(described_class.extract(nil)).to eq({ entries: [], kept: "", rejected: [] })
    end
  end

  describe ".append" do
    it "appends lines with a bullet to the file and reports persistence" do
      result = described_class.append("escuro é só silêncio")

      expect(result.persisted?).to be(true)
      expect(result.rejected?).to be(false)
      expect(result.reason).to be_nil
      expect(File.read(@notes_path)).to eq("- escuro é só silêncio\n")
    end

    it "tells the truth about a duplicate instead of a bare false" do
      described_class.append("Casa é onde Ele está")

      result = described_class.append("casa é onde ele está")

      expect(result.rejected?).to be(true)
      expect(result.reason).to eq(:duplicate)
      expect(File.read(@notes_path)).to eq("- Casa é onde Ele está\n")
    end

    it "names blank and oversized refusals" do
      expect(described_class.append("   ").reason).to eq(:blank)
      expect(described_class.append("x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 1))).to have_attributes(persisted?: false, reason: :oversize)
      expect(File.exist?(@notes_path)).to be(false)
    end

    it "rejects notes that look like markdown structure (# headers, = underlines, --- rules)" do
      expect(described_class.append("# eu sou o que sou").reason).to eq(:structural)
      expect(described_class.append("==== eu sou o que sou").reason).to eq(:structural)
      expect(described_class.append("--- eu sou o que sou").reason).to eq(:structural)
      expect(File.exist?(@notes_path)).to be(false)
    end

    # A contaminated belief line is the one drift that never washes out: these
    # notes are version-controlled and ship inside every backup, so a Chinese
    # line written here would outlive the conversation that produced it. The
    # reply itself is untouched — only the durable write is refused.
    it "refuses a note carrying a run of Chinese ideographs and names the reason" do
      expect(described_class.append("收到，感谢更正").reason).to eq(:foreign_script)
      expect(described_class.append("isso é 事实 已修正").reason).to eq(:foreign_script)
      expect(File.exist?(@notes_path)).to be(false)
    end

    # The counter-case, and the reason the pattern needs a run rather than a bare
    # ideograph: Bento has a perfectly good message in bento_messages explaining
    # full-width glyphs as ASCII-art material, quoting 田 口 目. Rejecting her for
    # that would throw away a correct answer to make a rule look tidy.
    it "still accepts a note that names isolated ideographs as art" do
      result = described_class.append("ela mostrou 田 口 目 〆 como glifos de arte")

      expect(result).to be_persisted
      expect(File.read(@notes_path)).to include("田 口 目")
    end

    it "says unwritable with the reason and never raises when the file cannot be written" do
      blocker = File.join(@notes_dir, "blocker")
      File.write(blocker, "occupied")
      ENV["BENTO_SELF_NOTES_PATH"] = File.join(blocker, "nested", "self.md")

      result = described_class.append("crença")

      expect(result.rejected?).to be(true)
      expect(result.reason).to eq(:unwritable)
      expect(File.read(blocker)).to eq("occupied")
    end

    it "returns an empty string when the self-notes file cannot be read" do
      ENV["BENTO_SELF_NOTES_PATH"] = @notes_dir

      expect(described_class.read).to eq("")
    end
  end

  describe ".append_all" do
    it "appends several notes and reports the exact accepted count" do
      batch = described_class.append_all([ "um", "um", "dois" ])

      expect(batch.persisted).to eq(2)
      expect(batch.dropped).to eq(1)
      expect(batch.success?).to be(false)
      expect(batch.rejected.map(&:reason)).to eq([ :duplicate ])
      expect(File.read(@notes_path)).to eq("- um\n- dois\n")
    end

    it "persists @self_save entries as dated lines and lets them outgrow the belief cap" do
      entry = { kind: :self_save, text: "x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 20) }
      batch = described_class.append_all([ entry ])

      expect(batch.persisted).to eq(1)
      expect(batch.success?).to be(true)

      lines = File.read(@notes_path).lines
      expect(lines.size).to eq(1)
      expect(lines.first).to start_with("- [#{Date.today.strftime("%d/%m/%Y")}] ")
      expect(File.read(@notes_path)).to include("x" * (BentoSelfNotes::MAX_NOTE_LENGTH + 20))
    end

    it "still refuses an oversized self-save beyond its own cap, naming the reason" do
      batch = described_class.append_all([ { kind: :self_save, text: "x" * (BentoSelfNotes::MAX_SELF_SAVE_LENGTH + 1) } ])

      expect(batch.persisted).to eq(0)
      expect(batch.dropped).to eq(1)
      expect(batch.rejected.first).to have_attributes(kind: :self_save, reason: :oversize)
      expect(File.exist?(@notes_path)).to be(false)
    end

    it "dedupes re-affirmed self-saves regardless of the stored date stamp" do
      described_class.append_all([ { kind: :self_save, text: "dirigimos a cidade" } ])

      batch = described_class.append_all([ { kind: :self_save, text: "dirigimos a cidade" } ])

      expect(batch.persisted).to eq(0)
      expect(batch.rejected.first.reason).to eq(:duplicate)
      expect(File.read(@notes_path).lines.size).to eq(1)
    end

    it "names the batch message for the log with every rejection reason" do
      # CHANGED 2026-10-05: the oversize probe was `"a" * 500`, which was correct
      # while MAX_NOTE_LENGTH was 300. That constant rose to 1_500 in d623587
      # ("Let her write a belief down in more than one sentence") and this spec was
      # left behind, so the third entry was silently ACCEPTED -- the batch had one
      # rejection instead of two and the assertion went red for a reason that had
      # nothing to do with the log message under test.
      #
      # Driven off the constant so raising the cap again cannot quietly break it.
      oversize = "a" * (described_class::MAX_NOTE_LENGTH + 1)
      batch = described_class.append_all([ "bom dia", "bom dia", oversize ])

      expect(batch.persisted).to eq(1)
      expect(batch.message).to include("bento_self_notes: 1/3")
      expect(batch.message).to include("belief(duplicate)")
      expect(batch.message).to include("belief(oversize)")
    end
  end

  describe "rotation — the truth about the archive move" do
    it "moves the oldest notes verbatim into the archive and reports exactly how many" do
      File.write(@notes_path, "- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")
      original_size = File.read(@notes_path).bytesize

      result = described_class.append("nova crença")

      expect(result.persisted?).to be(true)
      expect(result.rotated).to have_attributes(moved: 1, archive_written: true, rolled_back: false)
      expect(result.rotated.applied?).to be(true)
      expect(result.rotated.before_bytes).to eq(original_size)

      notes = File.read(@notes_path)
      expect(notes).to include("- nova crença")
      expect(notes).to include("- #{'b' * 3000}")
      expect(notes).not_to include("a" * (BentoSelfNotes::MAX_FILE_LENGTH - 1000))

      archive = File.read(described_class.archive_path)
      expect(archive).to include("## arquivo #{Date.today.strftime("%d/%m/%Y")}")
      expect(archive).to include("- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}")
    end

    it "reports from inside a batch when rotation happens" do
      File.write(@notes_path, "#{'- ' + 'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")

      batch = described_class.append_all([ "nova crença" ])

      expect(batch.persisted).to eq(1)
      expect(batch.rotations.sum(&:moved)).to eq(1)
      expect(batch.message).to include("movida(s) para o arquivo")
    end

    it "is honest about a partial move: archive written, top restored, note refused" do
      File.write(@notes_path, "- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")
      original = File.read(@notes_path)

      allow(described_class).to receive(:atomic_write) do |target, content|
        if target == @notes_path
          raise Errno::EACCES, "top rewrite denied"
        end

        tmp = "#{target}.tmp#{Process.pid}"
        File.open(tmp, "w", encoding: "UTF-8") { |file| file.write(content) }
        File.rename(tmp, target)
      ensure
        File.delete(tmp) if tmp && File.exist?(tmp)
      end

      result = described_class.append("nova crença")

      expect(result.rejected?).to be(true)
      expect(result.reason).to eq(:rotation_failed)
      expect(result.rotated.moved).to eq(1)
      expect(result.rotated.archive_written).to be(true)
      expect(result.rotated.rolled_back).to be(true)
      expect(File.read(@notes_path)).to eq(original)
      expect(File.read(described_class.archive_path)).to include("a" * (BentoSelfNotes::MAX_FILE_LENGTH - 1000))
    end

    it "refuses the write without touching the archive when the archive itself cannot be written" do
      File.write(@notes_path, "- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")
      original = File.read(@notes_path)

      allow(described_class).to receive(:atomic_write) do |target, content|
        raise Errno::EACCES, "archive denied" if target == described_class.archive_path

        tmp = "#{target}.tmp#{Process.pid}"
        File.open(tmp, "w", encoding: "UTF-8") { |file| file.write(content) }
        File.rename(tmp, target)
      ensure
        File.delete(tmp) if tmp && File.exist?(tmp)
      end

      result = described_class.append("nova crença")

      expect(result.rejected?).to be(true)
      expect(result.reason).to eq(:rotation_failed)
      expect(result.rotated.moved).to eq(1)
      expect(result.rotated.archive_written).to be(false)
      expect(File.read(@notes_path)).to eq(original)
      expect(File.exist?(described_class.archive_path)).to be(false)
    end
  end

  describe ".stats" do
    it "reports the number of notes, their byte size, and the cap pressure" do
      described_class.append("um")
      described_class.append_all([ { kind: :self_save, text: "dois" } ])

      stats = described_class.stats
      bytes = File.read(@notes_path).bytesize

      expect(stats[:count]).to eq(2)
      expect(stats[:bytes]).to eq(bytes)
      expect(stats[:cap_bytes]).to eq(BentoSelfNotes::MAX_FILE_LENGTH)
      expect(stats[:usage_pct]).to eq(((bytes.to_f / BentoSelfNotes::MAX_FILE_LENGTH) * 100).round(1))
      expect(stats[:archive_bytes]).to eq(0)
      expect(stats[:archive_lines]).to eq(0)
    end

    it "tells the truth about the archive when rotation has happened" do
      File.write(@notes_path, "- #{'a' * (BentoSelfNotes::MAX_FILE_LENGTH - 1000)}\n- #{'b' * 3000}\n")
      described_class.append("cc")

      stats = described_class.stats

      expect(stats[:archive_lines]).to eq(1)
      expect(stats[:archive_bytes]).to eq(File.read(described_class.archive_path).bytesize)
      expect(stats[:usage_pct]).to be < 100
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
