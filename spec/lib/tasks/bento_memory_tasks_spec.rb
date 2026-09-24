require "rails_helper"
require "rake"
Rake::Task.define_task(:environment)
load Rails.root.join("lib/tasks/bento.rake").to_s

RSpec.describe "Bento memory rake tasks" do
  it "runs compaction with a business id" do
    business = create(:business)
    expect(BentoMemoryCompactionJob).to receive(:perform_now).with(business.id).and_return(archived: 1, skipped: 0)

    Rake::Task["bento:memory:compact"].invoke(business.id)
  end

  it "runs export, import, and identity sync entrypoints" do
    business = create(:business)
    expect(BentoMemoryExportJob).to receive(:perform_now).with(business.id, "/tmp/diaries").and_return(exported: 1, files: 1)
    expect(BentoMemoryImportJob).to receive(:perform_now).with(business.id, "/tmp/diaries").and_return(imported: 1, skipped: 0)
    expect(BentoIdentitySyncJob).to receive(:perform_now).with(source_dir: Rails.root.join("config/bento").to_s, runtime_dir: "/tmp/runtime").and_return(copied: [], warnings: [])

    Rake::Task["bento:memory:export"].invoke(business.id, "/tmp/diaries")
    Rake::Task["bento:memory:import"].invoke(business.id, "/tmp/diaries")
    Rake::Task["bento:sync_identity"].invoke("/tmp/runtime")
  end

  it "keeps the existing diary and orphan task entrypoints" do
    business = create(:business)
    expect(DiaryImport).to receive(:call).with(business, "/tmp/diaries").and_return(imported: 1, skipped: 0)
    expect(BentoOrphanBlobPurgeJob).to receive(:perform_now)

    Rake::Task["bento:import_diary"].invoke(business.id, "/tmp/diaries")
    Rake::Task["bento:purge_orphans"].invoke
  end
end
