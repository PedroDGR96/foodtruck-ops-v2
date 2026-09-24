require "rails_helper"

RSpec.describe BentoMemoryCompactor do
  let(:business) { create(:business) }
  let(:adapter) { LmStudio::MockClient.new }

  before do
    LmStudio::Registry.reset!
    LmStudio::Registry.register(:lm_studio, adapter)
  end

  after { LmStudio::Registry.reset! }

  it "archives and prunes each eligible month transactionally" do
    old = 400.days.ago
    message = nil
    Tenancy.with_business(business) do
      message = create(:bento_message, business: business, role: "user", content: "fato antigo", created_at: old)
      create(:bento_message, business: business, role: "assistant", content: "resposta antiga", created_at: old + 1.hour)
    end
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo mensal" } } ] })
    )

    result = described_class.call(business)

    expect(result[:archived]).to eq(1)
    Tenancy.with_business(business) do
      archive = BentoLongTermMemory.sole
      expect(archive.summary).to eq("resumo mensal")
      expect(archive.body).to include("fato antigo")
      expect(BentoMessage.where(id: message.id)).not_to exist
      expect(BentoSyncState.fetch("compaction_watermark:#{business.id}")).to eq(archive.pruned_through.iso8601)
    end
  end

  it "groups old messages by month" do
    Tenancy.with_business(business) do
      create(:bento_message, business: business, content: "oldest", created_at: 500.days.ago)
      create(:bento_message, business: business, content: "older", created_at: 400.days.ago)
    end
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo" } } ] })
    )

    expect(described_class.call(business)[:archived]).to eq(2)
    expect(Tenancy.with_business(business) { BentoLongTermMemory.count }).to eq(2)
  end

  it "is idempotent and does not call the engine for an archived month" do
    old = 400.days.ago
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "once", created_at: old) }
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo" } } ] })
    )

    expect(described_class.call(business)[:archived]).to eq(1)
    expect(adapter).not_to receive(:chat)
    expect(described_class.call(business)[:skipped]).to eq(0)
  end

  it "skips a month without deleting rows when the engine is unavailable" do
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "keep", created_at: 400.days.ago) }
    allow(adapter).to receive(:chat).and_return(LmStudio::Response.new(502, { "error" => "down" }))

    result = described_class.call(business)

    expect(result[:skipped]).to eq(1)
    Tenancy.with_business(business) do
      expect(BentoMessage.where(content: "keep")).to exist
      expect(BentoLongTermMemory).not_to exist
    end
  end

  it "skips without deleting when the adapter raises" do
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "keep", created_at: 400.days.ago) }
    allow(adapter).to receive(:chat).and_raise(StandardError, "engine down")

    expect(described_class.call(business)[:skipped]).to eq(1)
    Tenancy.with_business(business) { expect(BentoMessage.where(content: "keep")).to exist }
  end

  it "does not delete rows when archive persistence fails" do
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "keep", created_at: 400.days.ago) }
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo" } } ] })
    )
    allow_any_instance_of(BentoLongTermMemory).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)

    expect { described_class.call(business) }.to raise_error(ActiveRecord::RecordInvalid)
    Tenancy.with_business(business) { expect(BentoMessage.where(content: "keep")).to exist }
  end

  it "does not prune when a concurrent compactor wins the period archive" do
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "keep", created_at: 400.days.ago) }
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo" } } ] })
    )
    allow(BentoLongTermMemory).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)

    result = described_class.call(business)

    expect(result[:archived]).to eq(0)
    expect(result[:skipped]).to eq(1)
    Tenancy.with_business(business) { expect(BentoMessage.where(content: "keep")).to exist }
  end

  it "enforces one archive per business and month" do
    Tenancy.with_business(business) do
      attributes = {
        business: business,
        period: Date.new(2025, 1, 31),
        summary: "one",
        body: "one",
        pruned_through: 400.days.ago
      }
      create(:bento_long_term_memory, **attributes)

      expect { create(:bento_long_term_memory, **attributes) }.to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  it "does not include another business's messages" do
    other = create(:business)
    Tenancy.with_business(business) { create(:bento_message, business: business, content: "mine", created_at: 400.days.ago) }
    Tenancy.with_business(other) { create(:bento_message, business: other, content: "theirs", created_at: 400.days.ago) }
    allow(adapter).to receive(:chat).and_return(
      LmStudio::Response.new(200, { "choices" => [ { "message" => { "content" => "resumo" } } ] })
    )

    described_class.call(business)

    Tenancy.with_business(other) { expect(BentoMessage.where(content: "theirs")).to exist }
  end
end
