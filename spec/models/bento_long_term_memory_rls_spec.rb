require "rails_helper"

RSpec.describe "bento_long_term_memories RLS" do
  let(:business) { create(:business) }

  it "has FORCE RLS enabled" do
    forced = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT relforcerowsecurity FROM pg_class WHERE relname = 'bento_long_term_memories'
    SQL

    expect(forced).to be(true)
  end

  it "has the tenant_isolation policy" do
    policies = ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT policyname FROM pg_policies WHERE tablename = 'bento_long_term_memories'
    SQL

    expect(policies).to include("tenant_isolation")
  end

  it "blocks Active Record and raw reads outside tenancy" do
    expect { BentoLongTermMemory.count }.to raise_error(Tenancy::TenantNotSetError)
    expect do
      ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM bento_long_term_memories")
    end.to raise_error(ActiveRecord::StatementInvalid, /invalid input syntax|app\.business_id/)
  end

  it "allows tenant writes and isolates other businesses" do
    memory = Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, summary: "inside")
    end
    other = create(:business)

    Tenancy.with_business(other) do
      expect(BentoLongTermMemory.where(id: memory.id)).not_to exist
    end
  end
end
