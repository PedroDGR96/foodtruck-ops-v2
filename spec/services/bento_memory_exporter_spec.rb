require "rails_helper"
require "tmpdir"

RSpec.describe BentoMemoryExporter do
  let(:business) { create(:business) }

  it "exports user and assistant rows as [sync] lines and advances the watermark" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        [
          create(:bento_message, business: business, role: "user", content: "linha um", created_at: Time.zone.local(2026, 1, 2, 10, 11)),
          create(:bento_message, business: business, role: "assistant", content: "linha dois", created_at: Time.zone.local(2026, 1, 2, 10, 12))
        ]
      end

      result = described_class.call(business, dir)
      content = File.read(File.join(dir, "2026-01-02.md"))

      expect(result).to eq(exported: 2, files: 1)
      expect(content).to include("- 10:11 [sync] EU (web): linha um")
      expect(content).to include("- 10:12 [sync] Bento: linha dois")
      cursor = JSON.parse(BentoSyncState.fetch("export_id:#{business.id}"))
      expect(cursor["sync_sequence"]).to eq(created.last.sync_sequence)
      expect(cursor["created_at"]).to eq(created.last.created_at.utc.iso8601(6))
      expect(described_class.call(business, dir)[:exported]).to eq(0)
    end
  end

  # The exporter is the one surface where a drifted line must be KEPT rather
  # than refused: it is the verbatim record, its per-message signature has to
  # keep matching across resumes, and dropping a message here would be silent
  # data loss of her original words. So the line is written as it happened and
  # labelled. BentoSelfNotes uses the opposite policy for beliefs — a curated
  # claim about herself, which she must not be allowed to write in Chinese.
  it "keeps a drifted message, labels it, and still dedupes it on re-export" do
    Dir.mktmpdir do |dir|
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "assistant",
                              content: "收到，感谢更正。事实已修正", created_at: Time.zone.local(2026, 1, 2, 10, 12))
      end

      described_class.call(business, dir)
      content = File.read(File.join(dir, "2026-01-02.md"))

      expect(content).to include("收到，感谢更正。事实已修正")
      expect(content).to include(described_class::CJK_RUN_NOTICE)

      # The label must not cost us the message, or the dedup signature with it.
      expect(described_class.call(business, dir)[:exported]).to eq(0)
      expect(File.read(File.join(dir, "2026-01-02.md")).scan(/bento-export:/).size).to eq(1)
    end
  end

  it "leaves an ordinary message unlabelled" do
    Dir.mktmpdir do |dir|
      Tenancy.with_business(business) do
        # A single ideograph is not drift — she names full-width glyphs as art.
        create(:bento_message, business: business, role: "assistant",
                              content: "ela mostrou 田 口 目 〆 como arte", created_at: Time.zone.local(2026, 1, 2, 10, 12))
      end

      described_class.call(business, dir)

      expect(File.read(File.join(dir, "2026-01-02.md"))).not_to include(described_class::CJK_RUN_NOTICE)
    end
  end

  it "uses created time before UUID ordering so a later-created lower UUID is not skipped" do
    Dir.mktmpdir do |dir|
      high_id = "ffffffff-ffff-ffff-ffff-ffffffffffff"
      low_id = "00000000-0000-0000-0000-000000000001"
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "primeiro",
                 id: high_id, created_at: Time.zone.local(2026, 1, 2, 10, 11))
        create(:bento_message, business: business, role: "assistant", content: "depois",
                 id: low_id, created_at: Time.zone.local(2026, 1, 2, 10, 12))
      end

      expect(described_class.call(business, dir)[:exported]).to eq(2)
      expect(described_class.call(business, dir)[:exported]).to eq(0)
      expect(File.read(File.join(dir, "2026-01-02.md")).scan(/bento-export:/).size).to eq(2)
    end
  end

  it "does not skip a same-timestamp lower UUID inserted after a prior export" do
    Dir.mktmpdir do |dir|
      high_id = "ffffffff-ffff-ffff-ffff-ffffffffffff"
      low_id = "00000000-0000-0000-0000-000000000001"
      created_at = Time.zone.local(2026, 1, 2, 10, 11)
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "high",
                 id: high_id, created_at: created_at)
      end

      expect(described_class.call(business, dir)[:exported]).to eq(1)
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "assistant", content: "low",
                 id: low_id, created_at: created_at)
      end

      expect(described_class.call(business, dir)[:exported]).to eq(1)
      expect(File.read(File.join(dir, "2026-01-02.md")).scan(/bento-export:/).size).to eq(2)
    end
  end

  it "recovers an invalid legacy cursor by exporting from the beginning" do
    Dir.mktmpdir do |dir|
      Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "legacy",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
        BentoSyncState.advance("export_id:#{business.id}", "legacy-id")
      end

      expect(described_class.call(business, dir)[:exported]).to eq(1)
    end
  end

  it "recovers a partial append without duplicating a committed export line" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "uma linha",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
      end
      path = File.join(dir, "2026-01-02.md")
      File.write(path, "- 10:11 [sync] EU (web): uma linha")

      expect(described_class.call(business, dir)[:exported]).to eq(1)

      expected = "- 10:11 [sync] EU (web): uma linha <!-- bento-export:#{created.id} -->\n"
      expect(File.binread(path)).to eq(expected)
    end
  end

  it "writes a complete line into an empty file" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "empty",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
      end
      path = File.join(dir, "2026-01-02.md")
      File.binwrite(path, "")

      expect(described_class.call(business, dir)[:exported]).to eq(1)

      expect(File.binread(path)).to eq("- 10:11 [sync] EU (web): empty <!-- bento-export:#{created.id} -->\n")
    end
  end

  it "completes a committed line that lost its final newline" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "committed",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
      end
      signature = "<!-- bento-export:#{created.id} -->"
      File.write(File.join(dir, "2026-01-02.md"), "- 10:11 [sync] EU (web): committed #{signature}")

      expect(described_class.call(business, dir)[:exported]).to eq(1)

      content = File.read(File.join(dir, "2026-01-02.md"))
      expect(content).to end_with("\n")
      expect(content.scan(/bento-export:/).size).to eq(1)
    end
  end

  it "does not duplicate a complete line ending with a newline" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "complete",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
      end
      path = File.join(dir, "2026-01-02.md")
      expected = "- 10:11 [sync] EU (web): complete <!-- bento-export:#{created.id} -->\n"
      File.binwrite(path, expected)

      expect(described_class.call(business, dir)[:exported]).to eq(1)
      expect(File.binread(path)).to eq(expected)
    end
  end

  it "reconciles an append when the watermark update fails after fsync" do
    Dir.mktmpdir do |dir|
      created = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", content: "após falha",
                 created_at: Time.zone.local(2026, 1, 2, 10, 11))
      end
      allow_any_instance_of(BentoSyncState).to receive(:update!).and_raise(StandardError, "crash")

      expect { described_class.call(business, dir) }.to raise_error(StandardError, "crash")

      allow_any_instance_of(BentoSyncState).to receive(:update!).and_call_original
      expect(described_class.call(business, dir)[:exported]).to eq(1)
      content = File.read(File.join(dir, "2026-01-02.md"))
      expect(content.scan(/bento-export:/).size).to eq(1)
      expect(content).to include("<!-- bento-export:#{created.id} -->")
    end
  end

  it "does not export another business's messages" do
    Dir.mktmpdir do |dir|
      other = create(:business)
      Tenancy.with_business(other) { create(:bento_message, business: other, content: "segredo", created_at: 1.day.ago) }

      described_class.call(business, dir)

      expect(Dir.children(dir)).to be_empty
    end
  end
end
