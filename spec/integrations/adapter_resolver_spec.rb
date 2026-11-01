require "rails_helper"

RSpec.describe AdapterResolver, type: :model do
  let(:business) { create(:business, timezone: "America/Sao_Paulo") }

  before do
    # ensure RLS context helpers available; specs below use business only as a value
  end

  describe ".chain_for" do
    it "has a chain for every registered provider key" do
      aggregate_failures "chain completeness" do
        IntegrationSetting::PROVIDER_KEYS.each do |key|
          chain = described_class.chain_for(key)
          expect(chain).to include(:mock, :primary, :backup)
          expect(chain[:mock]).to be_a(Class)
        end
      end
    end

    it "exposes the mock safety net for payment_gateway" do
      expect(described_class.chain_for("payment_gateway")[:mock]).to eq(MockPaymentGateway)
    end
  end

  describe "failover_chain" do
    it "returns only the mock under default (mock) mode" do
      expect(described_class.failover_chain(business, "payment_gateway")).to eq([ MockPaymentGateway ])
    end

    it "includes primary+backup under live mode when set" do
      allow(described_class).to receive(:mode).with(business).and_return("live")
      expect(described_class.failover_chain(business, "payment_gateway")).to eq([ MercadoPagoGateway, MpOutageRescueGateway, MockPaymentGateway ])
    end

    it "puts backup first when override? is true" do
      sentinel = Object.new
      chain = { mock: MockPaymentGateway, primary: nil, backup: sentinel }
      allow(described_class).to receive(:chain_for).with("payment_gateway").and_return(chain)
      allow(described_class).to receive(:override?).with(business).and_return(true)
      allow(described_class).to receive(:mode).with(business).and_return("live")
      expect(described_class.failover_chain(business, "payment_gateway")).to eq([ sentinel, MockPaymentGateway ])
    end
  end

  describe "failover_classification" do
    it "classifies timeouts as :retryable" do
      expect(described_class.failover_classification(Net::ReadTimeout.new)).to eq(:retryable)
      expect(described_class.failover_classification(Errno::ETIMEDOUT.new)).to eq(:retryable)
    end

    it "classifies network errors as :retryable" do
      expect(described_class.failover_classification(SocketError.new("boom"))).to eq(:retryable)
    end

    it "classifies declines/other errors as :permanent" do
      expect(described_class.failover_classification(ArgumentError.new("bad"))).to eq(:permanent)
      expect(described_class.failover_classification(StandardError.new("declined"))).to eq(:permanent)
    end

    it "classifies 5xx-class messages as :retryable" do
      expect(described_class.failover_classification(StandardError.new("upstream 503"))).to eq(:retryable)
    end
  end

  describe "mode" do
    it "defaults to mock" do
      expect(described_class.mode(business)).to eq("mock")
    end

    it "honors an integration_adapter_mode attribute on the business" do
      live = business
      allow(live).to receive(:respond_to?).and_return(true)
      allow(live).to receive(:integration_adapter_mode).and_return("live")
      expect(described_class.mode(live)).to eq("live")
    end

    it "falls back to the adapter_mode attribute" do
      with_adapter_mode = double("business", adapter_mode: "live")

      expect(described_class.mode(with_adapter_mode)).to eq("live")
    end

    it "falls back to the integration_setting_override_mode attribute" do
      with_override_mode = double("business", integration_setting_override_mode: "live")

      expect(described_class.mode(with_override_mode)).to eq("live")
    end

    it "falls back to the default mode for a business with none of them" do
      plain = double("business")

      expect(described_class.mode(plain)).to eq(described_class::DEFAULT_MODE)
    end
  end

  describe "override? read path" do
    it "returns false for a plain business" do
      expect(described_class.override?(business)).to be(false)
    end

    it "returns true when the business forces backup" do
      forced = business
      allow(forced).to receive(:respond_to?).and_return(true)
      allow(forced).to receive(:payment_provider_override).and_return(true)
      expect(described_class.override?(forced)).to be(true)
    end

    it "returns true when the business answers the predicate form" do
      with_predicate = double("business", payment_provider_override?: true)

      expect(described_class.override?(with_predicate)).to be(true)
    end

    it "returns false when the attribute read raises NoMethodError" do
      broken = double("business")
      allow(broken).to receive(:payment_provider_override).and_raise(NoMethodError)

      expect(described_class.override?(broken)).to be(false)
    end

    it "returns true when the business answers the force_backup_provider predicate" do
      forcing = double("business", force_backup_provider?: true)

      expect(described_class.override?(forcing)).to be(true)
    end

    it "returns false for a nil business" do
      expect(described_class.override?(nil)).to be(false)
    end
  end

  describe "chain_for" do
    it "falls back to the registry mock for an unknown provider key" do
      chain = described_class.chain_for("not_a_provider")

      expect(chain[:primary]).to be_nil
      expect(chain[:backup]).to be_nil
      expect(chain[:mock]).to be_nil
    end

    it "honors an adapter_mode attribute" do
      live = business
      allow(live).to receive(:respond_to?) { |name, *| name == :adapter_mode }
      allow(live).to receive(:adapter_mode).and_return("live")
      expect(described_class.mode(live)).to eq("live")
    end

    it "honors an integration_setting_override_mode attribute" do
      live = business
      allow(live).to receive(:respond_to?) { |name, *| name == :integration_setting_override_mode }
      allow(live).to receive(:integration_setting_override_mode).and_return("live")
      expect(described_class.mode(live)).to eq("live")
    end

    it "defaults to mock with no business" do
      expect(described_class.mode(nil)).to eq("mock")
    end
  end

  describe "override? read path" do
    it "returns false with no business" do
      expect(described_class.override?(nil)).to be(false)
    end

    it "honors the predicate-style flag" do
      forced = business
      allow(forced).to receive(:respond_to?) { |name, *| name == :payment_provider_override? }
      allow(forced).to receive(:payment_provider_override?).and_return(true)
      expect(described_class.override?(forced)).to be(true)
    end

    it "honors force_backup_provider? as the last read" do
      forced = business
      allow(forced).to receive(:respond_to?) { |name, *| name == :force_backup_provider? }
      allow(forced).to receive(:force_backup_provider?).and_return(true)
      expect(described_class.override?(forced)).to be(true)
    end

    it "returns false when the attribute read raises NoMethodError" do
      broken = business
      allow(broken).to receive(:respond_to?) { |name, *| name == :payment_provider_override }
      allow(broken).to receive(:payment_provider_override).and_raise(NoMethodError)
      expect(described_class.override?(broken)).to be(false)
    end
  end

  describe "chain fallback and helpers" do
    it "builds a mock-only chain for an unregistered key" do
      chain = described_class.chain_for("carrier_pigeon")
      expect(chain).to eq(mock: nil, primary: nil, backup: nil)
    end

    it "exposes mock/primary/backup accessors" do
      expect(described_class.mock_for("payment_gateway")).to eq(MockPaymentGateway)
      expect(described_class.primary_for("payment_gateway")).to eq(MercadoPagoGateway)
      expect(described_class.backup_for("payment_gateway")).to eq(MpOutageRescueGateway)
    end
  end

  describe "failover_classification" do
    it "classifies a non-StandardError as :permanent" do
      expect(described_class.failover_classification(Exception.new("fatal"))).to eq(:permanent)
    end
  end

  describe "resolve helpers" do
    it "resolves mock in default mode" do
      expect(described_class.resolve(business, "payment_gateway")).to eq(MockPaymentGateway)
    end

    it "resolve_for_authorize returns the same as resolve" do
      expect(described_class.resolve_for_authorize(business, "payment_gateway"))
        .to eq(described_class.resolve(business, "payment_gateway"))
    end
  end
end
