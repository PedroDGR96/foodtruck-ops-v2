require "rails_helper"

RSpec.describe OrderService, type: :service do
  let(:business) { create(:business, timezone: "America/Sao_Paulo") }
  let(:payment_gateway) { MockPaymentGateway }
  let(:marketplace) { MockMarketplaceProvider }
  let(:order_details) { { merchant_id: 42, platform: "ifood", total_amount: 100.0 } }

  subject(:service) { described_class.new(payment_gateway: payment_gateway, marketplace_provider: marketplace) }

  def with_tenant
    Tenancy.with_business(business) { yield }
  end

  before do
    Tenancy.with_business(business) do
      create(:integration_setting, business: business, provider_key: "payment_gateway",
                                   credentials: { api_key: "tenant_key", currency: "BRL" })
      create(:integration_setting, business: business, provider_key: "marketplace",
                                   credentials: { merchant_id: 42, platform: "ifood" })
    end
  end

  describe "#process_pos_payment" do
    it "drives the full authorize -> capture flow and marks paid" do
      result = with_tenant do
        service.process_pos_payment(
          order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1"
        )
      end

      expect(result[:success]).to be true
      expect(result[:payment_status]).to eq("paid")
      expect(result[:order_num]).to be_an(Integer)
    end

    it "passes the tenant's payment credentials to the gateway" do
      captured = nil
      allow(payment_gateway).to receive(:authorize) do |settings:, **|
        captured = settings
        { success: true, metadata: { auth_token: "tok" }, message: "ok" }
      end

      with_tenant do
        service.process_pos_payment(
          order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1"
        )
      end

      expect(captured).to include(api_key: "tenant_key", currency: "BRL")
    end

    it "is deterministic: same inputs yield the same order number" do
      first = with_tenant do
        service.process_pos_payment(order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1")
      end
      second = with_tenant do
        service.process_pos_payment(order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1")
      end

      expect(first[:order_num]).to eq(second[:order_num])
    end

    it "refunds when capture fails" do
      allow(payment_gateway).to receive(:capture).and_return(success: false, message: "capture failed")
      allow(payment_gateway).to receive(:refund).and_return(success: true, message: "refunded", metadata: {})

      result = with_tenant do
        service.process_pos_payment(
          order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1"
        )
      end

      expect(result[:success]).to be false
      expect(result[:message]).to include("Refund initiated")
      expect(result[:order_num]).to be_an(Integer)
    end

    it "returns failure immediately when marketplace order creation fails" do
      allow(marketplace).to receive(:create_order).and_return(success: false, message: "no capacity")

      result = with_tenant do
        service.process_pos_payment(
          order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1"
        )
      end

      expect(result[:success]).to be false
      expect(result[:message]).to include("Failed to create marketplace order")
    end

    it "returns a failure hash on an unexpected error" do
      allow(marketplace).to receive(:create_order).and_raise(StandardError, "boom")

      result = with_tenant do
        service.process_pos_payment(
          order_details: order_details, payment_method: "pix", amount: 100.0, order_id: "ord-1"
        )
      end

      expect(result[:success]).to be false
      expect(result[:message]).to include("Critical error")
    end
  end
end
