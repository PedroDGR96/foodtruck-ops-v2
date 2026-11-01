require "rails_helper"

RSpec.describe IntegrationSettings, type: :service do
  let(:business) { create(:business, timezone: "America/Sao_Paulo") }
  let(:other) { create(:business, timezone: "America/Sao_Paulo") }

  describe ".payment_settings" do
    it "returns the tenant's enabled payment credentials" do
      Tenancy.with_business(business) do
        create(:integration_setting, business: business, provider_key: "payment_gateway",
                                     credentials: { api_key: "mine", currency: "BRL" })
      end

      settings = Tenancy.with_business(business) { described_class.payment_settings }
      expect(settings).to eq(api_key: "mine", currency: "BRL")
    end

    it "falls back to the default currency when the tenant has no row" do
      settings = Tenancy.with_business(business) { described_class.payment_settings }
      expect(settings).to eq(currency: "BRL")
    end

    it "ignores another tenant's row" do
      Tenancy.with_business(other) do
        create(:integration_setting, business: other, provider_key: "payment_gateway",
                                     credentials: { api_key: "theirs" })
      end

      settings = Tenancy.with_business(business) { described_class.payment_settings }
      expect(settings).to eq(currency: "BRL")
    end

    it "ignores disabled rows" do
      Tenancy.with_business(business) do
        create(:integration_setting, business: business, provider_key: "payment_gateway",
                                     credentials: { api_key: "off" }, enabled: false)
      end

      settings = Tenancy.with_business(business) { described_class.payment_settings }
      expect(settings).to eq(currency: "BRL")
    end
  end

  describe ".marketplace_settings" do
    it "merges the tenant row with the call's merchant context" do
      Tenancy.with_business(business) do
        create(:integration_setting, business: business, provider_key: "marketplace",
                                     credentials: { merchant_id: 7 })
      end

      settings = Tenancy.with_business(business) do
        described_class.marketplace_settings(merchant_id: 42, platform: "ifood")
      end

      expect(settings).to eq(currency: "BRL", merchant_id: 42, platform: "ifood")
    end
  end

  describe ".base_settings" do
    it "raises without a tenant context" do
      expect { described_class.base_settings("payment_gateway") }.to raise_error(Tenancy::TenantNotSetError)
    end
  end
end
