require "rails_helper"
require "rake"
require "fileutils"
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

  it "runs the bidirectional bridge (export then import) with an explicit dir" do
    business = create(:business)
    dir = Rails.root.join("tmp/mem_sync_dir").tap { |d| FileUtils.mkdir_p(d) }.to_s
    expect(BentoMemoryExportJob).to receive(:perform_now).with(business.id, dir).and_return(exported: 1, files: 1)
    expect(BentoMemoryImportJob).to receive(:perform_now).with(business.id, dir).and_return(imported: 1, skipped: 0)

    Rake::Task["bento:memory:sync"].invoke(business.id, dir)
    FileUtils.rm_rf(dir)
  end

  it "defaults the sync dir to BENTO_RUNTIME_DIR/memory" do
    business = create(:business)
    dir = File.expand_path(Rails.root.join("tmp/mem_sync_runtime"))
    FileUtils.mkdir_p(File.join(dir, "memory"))
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("BENTO_RUNTIME_DIR").and_return(dir)
    expect(BentoMemoryExportJob).to receive(:perform_now).with(business.id, File.join(dir, "memory")).and_return(exported: 0, files: 0)
    expect(BentoMemoryImportJob).to receive(:perform_now).with(business.id, File.join(dir, "memory")).and_return(imported: 0, skipped: 0)

    Rake::Task["bento:memory:sync"].reenable
    Rake::Task["bento:memory:sync"].invoke(business.id)
    FileUtils.rm_rf(dir)
  end

  it "guards against a missing business id and a missing dir" do
    task = Rake::Task["bento:memory:sync"]
    task.reenable
    expect { task.invoke }.to raise_error(RuntimeError, /needs a business_id/)

    business = create(:business)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("BENTO_RUNTIME_DIR").and_return(nil)
    task.reenable
    expect { task.invoke(business.id) }.to raise_error(RuntimeError, /needs a dir argument/)
  end

  it "flags stranded queued/running messages past the cutoff across businesses and leaves fresh ones" do
    b1 = create(:business)
    b2 = create(:business)
    [
      [ b1, "queued", 5.hours.ago ],
      [ b2, "running", 3.hours.ago ],
      [ b1, "queued", 10.minutes.ago ]
    ].each do |business, status, updated_at|
      Tenancy.with_business(business) do
        BentoMessage.create!(business: business, role: "user", content: "orphan-#{status}", generation_status: status)
                    .update_column(:updated_at, updated_at)
      end
    end

    task = Rake::Task["bento:messages:reap"]
    task.reenable
    expect { task.invoke(1800) }.to output(/reaped=2/).to_stdout

    statuses = [ b1, b2 ].flat_map do |business|
      Tenancy.with_business(business) { BentoMessage.order(:created_at).pluck(:generation_status) }
    end
    expect(statuses).to contain_exactly("failed", "failed", "queued")
  end
end
