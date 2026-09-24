require "rails_helper"

RSpec.describe "Bento memory jobs" do
  it "delegates compaction to the service" do
    business = create(:business)
    expect(BentoMemoryCompactor).to receive(:call).with(business).and_return(archived: 1, skipped: 0)

    BentoMemoryCompactionJob.perform_now(business.id)
  end

  it "delegates export and import to the services" do
    business = create(:business)
    expect(BentoMemoryExporter).to receive(:call).with(business, "/tmp/diaries").and_return(exported: 1, files: 1)
    expect(BentoMemoryImporter).to receive(:call).with(business, "/tmp/diaries").and_return(imported: 1, skipped: 0, files: 1)

    BentoMemoryExportJob.perform_now(business.id, "/tmp/diaries")
    BentoMemoryImportJob.perform_now(business.id, "/tmp/diaries")
  end

  it "delegates identity sync to the service" do
    expect(BentoIdentitySync).to receive(:call).with(source_dir: "/config", runtime_dir: "/runtime").and_return(copied: [], warnings: [])

    BentoIdentitySyncJob.perform_now(source_dir: "/config", runtime_dir: "/runtime")
  end
end
