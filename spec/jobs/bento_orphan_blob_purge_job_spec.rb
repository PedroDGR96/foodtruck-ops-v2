require "rails_helper"

RSpec.describe BentoOrphanBlobPurgeJob, type: :job do
  def upload_blob(io, filename: "x.txt")
    ActiveStorage::Blob.create_and_upload!(
      io: io,
      filename: filename,
      content_type: "text/plain"
    )
  end

  it "purges unattached blobs older than 24h and keeps recent ones" do
    old = travel_to(2.days.ago) { upload_blob(StringIO.new("old")) }
    recent = travel_to(1.hour.ago) { upload_blob(StringIO.new("recent")) }

    described_class.perform_now

    expect(ActiveStorage::Blob.where(id: old.id).exists?).to be(false)
    expect(ActiveStorage::Blob.where(id: recent.id).exists?).to be(true)
  end

  it "never touches blobs that back a BentoFile" do
    business = create(:business)
    blob = Tenancy.with_business(business) do
      file = create(:bento_file, business: business, content_type: "text/plain")
      file.blob.update_column(:created_at, 2.days.ago)
      file.blob
    end

    expect { described_class.perform_now }.
      not_to(change { ActiveStorage::Blob.where(id: blob.id).count })
  end

  it "rechecks under lock when a selected orphan becomes attached" do
    blob = travel_to(2.days.ago) { upload_blob(StringIO.new("selected orphan")) }
    business = create(:business)

    job = described_class.new
    allow(job).to receive(:candidate_ids).and_wrap_original do |original, hours|
      ids = original.call(hours)
      Tenancy.with_business(business) do
        file = create(:bento_file, business: business, content_type: "text/plain")
        file.blob.attach(blob)
      end
      ids
    end

    job.perform_now

    expect(ActiveStorage::Blob.where(id: blob.id)).to exist
    expect(blob.reload.attachments).to exist
  end

  it "is a no-op when there is nothing to purge" do
    expect { described_class.perform_now }.not_to raise_error
  end
end
