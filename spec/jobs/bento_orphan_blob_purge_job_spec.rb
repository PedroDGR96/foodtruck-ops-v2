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

    # Pin the SELECTION, not the expectation.
    #
    # candidate_ids takes the oldest MAX_PURGES unattached blobs older than the
    # cutoff, across the whole table. On a shared test DB holding thousands of
    # orphans, this example's fixture ranks outside that window, is never examined,
    # and the assertion fails on global state it does not own -- which is exactly
    # what happened: 3041 orphans on 2026-10-05, 354 on the same afternoon, and the
    # example passing or failing purely on which side of MAX_PURGES the count fell.
    #
    # Handing perform exactly these two ids keeps the example hermetic while still
    # exercising the real purge path. "Keeps recent ones" is not weakened by this:
    # purge_candidate re-checks blob.created_at <= hours.hours.ago itself, so the
    # recent blob is refused by the job's own age guard rather than by the query.
    job = described_class.new
    allow(job).to receive(:candidate_ids).and_return([ old.id, recent.id ])

    job.perform_now

    expect(ActiveStorage::Blob.where(id: old.id).exists?).to be(false)
    expect(ActiveStorage::Blob.where(id: recent.id).exists?).to be(true)
  end

  it "bounds the sweep and considers the oldest orphans first" do
    # The bound is a safety property, not a tuning knob: an unbounded sweep walks
    # the entire blobs table inside a tenant transaction. Asserted literally so
    # that raising it to make a test pass is a visible, deliberate change.
    expect(described_class::MAX_PURGES).to eq(500)

    # Window shrunk so the ordering is checkable without creating 500 rows. The
    # fixtures are dated far enough back to be the oldest in the table, which is
    # the only assumption this example still makes about global state.
    stub_const("#{described_class}::MAX_PURGES", 2)
    oldest = travel_to(400.days.ago) { upload_blob(StringIO.new("oldest")) }
    middle = travel_to(300.days.ago) { upload_blob(StringIO.new("middle")) }
    travel_to(200.days.ago) { upload_blob(StringIO.new("newest")) }

    ids = described_class.new.send(:candidate_ids, 24)

    expect(ids).to eq([ oldest.id, middle.id ])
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
