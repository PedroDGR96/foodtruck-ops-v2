require "rails_helper"
require "tmpdir"

RSpec.describe BentoMemoryImporter do
  let(:business) { create(:business) }

  it "imports road lines, skips sync and system lines, and advances file watermark" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "2026-01-02.md")
      File.write(path, <<~DIARY)
        - 10:11 [sync] EU (web): já exportado
        - 10:12 EU: pergunta da rua
        - 10:13 Bento: resposta da rua
        - 10:14 Relator: system note
      DIARY

      result = described_class.call(business, dir)
      rows = Tenancy.with_business(business) { BentoMessage.order(:created_at).to_a }

      expect(result[:imported]).to eq(2)
      expect(rows.map(&:role)).to eq(%w[user assistant])
      expect(rows.map(&:content)).to eq([ "pergunta da rua", "resposta da rua" ])
      expect(BentoSyncState.fetch("import_sig:#{business.id}:2026-01-02.md")).to eq(Digest::SHA256.file(path).hexdigest)
      expect(described_class.call(business, dir)[:imported]).to eq(0)
    end
  end

  it "deduplicates repeated same-timestamp lines arriving together" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "day.md"), "- 10:00 EU: mesma mensagem\n- 10:00 EU: mesma mensagem\n")

      result = described_class.call(business, dir)

      expect(result[:imported]).to eq(1)
      expect(result[:skipped]).to eq(1)
      expect(Tenancy.with_business(business) { BentoMessage.where(content: "mesma mensagem").count }).to eq(1)
    end
  end

  it "rolls back a file when a later line fails" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "day.md"), "- 10:00 EU: first\n- 10:01 EU: second\n")
      original = BentoMessage.method(:create!)
      calls = 0
      allow(BentoMessage).to receive(:create!) do |**attrs|
        calls += 1
        raise "boom" if calls == 2
        original.call(**attrs)
      end

      expect { described_class.call(business, dir) }.to raise_error("boom")
      expect(Tenancy.with_business(business) { BentoMessage.count }).to eq(0)
      expect(BentoSyncState.fetch("import_sig:#{business.id}:day.md")).to be_nil
    end
  end

  it "returns zeroes for a missing directory" do
    expect(described_class.call(business, "/tmp/does-not-exist-bento-#{Process.pid}")).to eq(imported: 0, skipped: 0, files: 0)
  end

  it "uses the diary file's date and never stamps a future created_at" do
    travel_to Time.zone.parse("2026-09-27 03:55") do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "2026-09-26.md"), "- 23:57 EU: ultima da noite\n")
        File.write(File.join(dir, "2026-09-27.md"), "- 23:57 EU: noite ainda por vir\n")

        described_class.call(business, dir)
        rows = Tenancy.with_business(business) { BentoMessage.order(:created_at).to_a }

        expect(rows.map { |row| [ row.content, row.created_at ] }).to eq([
          [ "ultima da noite", Time.zone.parse("2026-09-26 23:57") ],
          [ "noite ainda por vir", Time.zone.parse("2026-09-27 03:55") ]
        ])
      end
    end
  end
end
