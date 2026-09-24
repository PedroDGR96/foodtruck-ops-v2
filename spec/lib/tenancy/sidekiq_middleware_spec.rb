require "rails_helper"

RSpec.describe Tenancy::SidekiqServerMiddleware do
  it "fails loudly when a job without a tenant touches tenant data" do
    expect do
      described_class.new.call(nil, {}, "default") { User.count }
    end.to raise_error(Tenancy::TenantNotSetError)
  end

  it "sets the tenant for a declared job" do
    business = create(:business)
    user = Tenancy.with_business(business) { create(:user, business: business) }

    count = described_class.new.call(nil, { "business_id" => business.id }, "default") { User.where(id: user.id).count }

    expect(count).to eq(1)
  end

  it "adds the current business to newly enqueued Sidekiq work" do
    business = create(:business)
    job = {}

    result = Current.set(business: business) do
      Tenancy::SidekiqClientMiddleware.new.call(nil, job, "default", nil) { :enqueued }
    end

    expect(result).to eq(:enqueued)
    expect(job).to include("business_id" => business.id)
  end

  it "does not add tenant context to the allowlisted global job" do
    business = create(:business)
    job = { "wrapped" => "BentoBlobCleanupJob" }

    Current.set(business: business) do
      Tenancy::SidekiqClientMiddleware.new.call(nil, job, "default", nil) { :enqueued }
    end

    expect(job).not_to have_key("business_id")
  end

  it "adds tenant context to unrelated jobs carrying a global marker" do
    business = create(:business)
    job = { "wrapped" => "SomeOtherJob", "bento_global" => true }

    Current.set(business: business) do
      Tenancy::SidekiqClientMiddleware.new.call(nil, job, "default", nil) { :enqueued }
    end

    expect(job).to include("business_id" => business.id)
  end

  it "adds tenant context to malformed payloads carrying a global marker" do
    business = create(:business)
    job = { "bento_global" => true }

    Current.set(business: business) do
      Tenancy::SidekiqClientMiddleware.new.call(nil, job, "default", nil) { :enqueued }
    end

    expect(job).to include("business_id" => business.id)
  end

  it "runs the allowlisted global job without stale tenant wrapping" do
    result = described_class.new.call(nil, { "wrapped" => "BentoBlobCleanupJob", "business_id" => SecureRandom.uuid }, "default") do
      Current.business_id
    end

    expect(result).to be_nil
  end

  it "retains tenant wrapping for unrelated jobs carrying a global marker" do
    business = create(:business)

    result = described_class.new.call(
      nil,
      { "wrapped" => "SomeOtherJob", "bento_global" => true, "business_id" => business.id },
      "default"
    ) { Current.business_id }

    expect(result).to eq(business.id)
  end

  it "retains tenant wrapping for malformed payloads carrying a global marker" do
    business = create(:business)

    result = described_class.new.call(
      nil,
      { "bento_global" => true, "business_id" => business.id },
      "default"
    ) { Current.business_id }

    expect(result).to eq(business.id)
  end
end
