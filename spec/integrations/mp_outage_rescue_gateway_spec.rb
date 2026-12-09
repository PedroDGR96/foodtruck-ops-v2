require "rails_helper"

RSpec.describe MpOutageRescueGateway, type: :model do
  let(:order_id) { "order-9" }

  it "authorizes success" do
    res = described_class.authorize(settings: { currency: "BRL" }, amount: 1.0, order_id: order_id, metadata: {})
    expect(res[:success]).to be true
    expect(res[:metadata][:auth_token]).to eq("rescue_auth_order-9")
  end

  it "captures/refunds/status all succeed" do
    expect(described_class.capture(settings: {}, order_id: order_id, auth_token: "x")[:success]).to be true
    expect(described_class.refund(settings: {}, amount: 1.0, order_id: order_id)[:success]).to be true
    expect(described_class.status(settings: {}, order_id: order_id)[:success]).to be true
  end

  it "test_connection available" do
    expect(described_class.test_connection(settings: {})[:success]).to be true
  end
end
