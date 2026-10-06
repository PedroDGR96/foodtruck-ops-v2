require "rails_helper"

RSpec.describe BentoLongTermMemory do
  let(:business) { create(:business) }

  it "returns recent summaries newest first and bounded" do
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, period: Date.new(2024, 1, 31), summary: "old")
      create(:bento_long_term_memory, business: business, period: Date.new(2024, 2, 29), summary: "new")
    end

    summary = Tenancy.with_business(business) { described_class.recent_summary(cap: 200) }

    expect(summary).to start_with("new")
    expect(summary).to include("old")
    expect(summary.length).to be <= 200
  end

  it "blocks reads outside tenancy" do
    expect { described_class.count }.to raise_error(Tenancy::TenantNotSetError)
  end
end
