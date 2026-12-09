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

  it "retrieves a relevant older thread beyond the three summaries in the stable prompt" do
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, period: Date.new(2025, 1, 31),
             summary: "plano antigo do jardim comunitário")
      3.times do |index|
        create(:bento_long_term_memory, business: business,
               period: Date.new(2025, index + 2, -1), summary: "resumo recente #{index}")
      end
    end

    result = Tenancy.with_business(business) do
      described_class.relevant_summary("Como estava o plano do jardim comunitário?")
    end

    expect(result).to include("arquivo 01/2025")
    expect(result).to include("plano antigo do jardim comunitário")
    expect(result).not_to include("resumo recente")
    expect(result.length).to be <= described_class::RECALL_CAP
  end

  it "returns no archive recall when the query has no searchable terms" do
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, summary: "memória", body: "memória")
    end

    expect(Tenancy.with_business(business) { described_class.relevant_summary("e com isso") }).to eq("")
  end
end
