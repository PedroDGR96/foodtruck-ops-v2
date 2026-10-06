require "rails_helper"
require "sidekiq/testing"

RSpec.describe BentoBlobCleanupJob, type: :job do
  it "deletes service bytes and any leftover blob row" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("orphan"),
      filename: "orphan.txt",
      content_type: "text/plain"
    )
    key = blob.key

    described_class.perform_now(key)

    expect(ActiveStorage::Blob.service.exist?(key)).to be(false)
    expect(ActiveStorage::Blob.where(key: key)).not_to exist
  end

  it "performs later without tenant context after the creating business is discarded" do
    Sidekiq::Testing.fake!
    previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :sidekiq
    business = create(:business)
    business.discard!
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("discarded tenant orphan"),
      filename: "orphan.txt",
      content_type: "text/plain"
    )
    key = blob.key

    Current.set(business: business) { described_class.perform_later(key) }
    payload = Sidekiq::Queues.jobs_by_queue.fetch("default").last

    expect(payload["wrapped"]).to eq("BentoBlobCleanupJob")
    expect(payload).not_to have_key("business_id")
    Tenancy::SidekiqServerMiddleware.new.call(nil, payload, "default") { described_class.perform_now(key) }
    expect(ActiveStorage::Blob.service.exist?(key)).to be(false)
    expect(ActiveStorage::Blob.where(key: key)).not_to exist
  ensure
    ActiveJob::Base.queue_adapter = previous_adapter if previous_adapter
    Sidekiq::Queues.clear_all
  end
end
