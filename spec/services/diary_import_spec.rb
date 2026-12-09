require "rails_helper"
require "tmpdir"

RSpec.describe DiaryImport do
  let(:business) { create(:business) }

  it "imports markdown files as assistant rows and is idempotent" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.md"), "memória do dia A")
      File.write(File.join(dir, "b.md"), "memória do dia B")

      expect(DiaryImport.call(business, dir)).to eq({ imported: 2, skipped: 0 })
      expect(DiaryImport.call(business, dir)).to eq({ imported: 0, skipped: 2 })

      Tenancy.with_business(business) do
        expect(BentoMessage.where(business: business, role: "assistant").count).to eq(2)
        expect(BentoMessage.where(business: business, role: "assistant").pluck(:content))
          .to match_array([ "memória do dia A", "memória do dia B" ])
      end
    end
  end

  it "rolls back the whole import when a later file fails" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.md"), "memória do dia A")
      File.write(File.join(dir, "b.md"), "memória do dia B")

      calls = 0
      original = BentoMessage.method(:create!)
      allow(BentoMessage).to receive(:create!) do |**attrs|
        calls += 1
        raise "boom" if calls == 2

        original.call(**attrs)
      end

      expect { DiaryImport.call(business, dir) }.to raise_error("boom")

      Tenancy.with_business(business) do
        expect(BentoMessage.where(business: business, role: "assistant").count).to eq(0)
      end
    end
  end

  it "returns zeroes when the directory is missing" do
    Dir.mktmpdir do |dir|
      expect(DiaryImport.call(business, File.join(dir, "nope"))).to eq({ imported: 0, skipped: 0 })
    end
  end
end
