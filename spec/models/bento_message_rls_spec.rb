require "rails_helper"

RSpec.describe "bento_messages RLS" do
  let(:business) { create(:business) }

  it "has FORCE RLS enabled" do
    forced = ActiveRecord::Base.connection.select_value(<<~SQL)
      SELECT relforcerowsecurity FROM pg_class WHERE relname = 'bento_messages'
    SQL

    expect(forced).to be(true)
  end

  it "has the tenant_isolation policy" do
    policies = ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT policyname FROM pg_policies WHERE tablename = 'bento_messages'
    SQL

    expect(policies).to include("tenant_isolation")
  end

  it "blocks Active Record reads outside tenancy" do
    expect { BentoMessage.count }.to raise_error(Tenancy::TenantNotSetError)
  end

  it "blocks raw reads outside tenancy" do
    expect { ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM bento_messages") }
      .to raise_error(ActiveRecord::StatementInvalid, /invalid input syntax|app\.business_id/)
  end

  it "blocks raw writes outside tenancy" do
    statement = <<~SQL
      INSERT INTO bento_messages (business_id, role, content, created_at, updated_at)
      VALUES ('00000000-0000-0000-0000-000000000000', 'user', 'x', now(), now())
      RETURNING id
    SQL

    expect { ActiveRecord::Base.connection.execute(statement) }
      .to raise_error(ActiveRecord::StatementInvalid, /invalid input syntax|app\.business_id/)
  end

  it "allows reads and writes inside tenancy" do
    message = Tenancy.with_business(business) do
      create(:bento_message, business: business, role: "user", content: "dentro do tenant")
    end

    Tenancy.with_business(business) do
      expect(BentoMessage.find(message.id).content).to eq("dentro do tenant")
    end
  end
end
