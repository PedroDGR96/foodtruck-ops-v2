require "rails_helper"

RSpec.describe Payment do
  let(:business) { create(:business) }

  around do |example|
    Tenancy.with_business(business) { example.run }
  end

  def within_tenant(&block)
    Tenancy.with_business(business, &block)
  end

  describe "enums" do
    it "supports cash, pix and card methods" do
      payment = within_tenant { build(:payment, method: "pix") }

      expect(payment).to be_pix
      expect(Payment.methods.keys).to contain_exactly("cash", "pix", "card")
    end

    it "defaults to the succeeded status" do
      payment = within_tenant { build(:payment) }

      expect(payment).to be_succeeded
    end
  end

  describe "validations" do
    it "requires a positive amount" do
      payment = within_tenant { build(:payment, amount: 0) }

      expect(payment).not_to be_valid

      payment = within_tenant { build(:payment, amount: nil) }

      expect(payment).not_to be_valid
    end

    it "requires an order" do
      payment = within_tenant { build(:payment, order: nil) }

      expect(payment).not_to be_valid
    end

    it "rejects an order from another business" do
      foreign_order = create(:order)

      payment = within_tenant { build(:payment, order: foreign_order, amount: 5.0) }

      expect(payment).not_to be_valid
    end

    it "cannot exceed the remaining order balance" do
      order = within_tenant { create(:order, :open, business: business, total: 30.0, subtotal: 30.0) }

      payment = within_tenant { build(:payment, order: order, amount: 31.0) }

      expect(payment).not_to be_valid
      expect(payment.errors[:amount]).to include("não pode exceder o saldo restante do pedido")
    end

    it "accepts a payment covering the remaining balance after a partial one" do
      order = within_tenant { create(:order, :open, business: business, total: 30.0, subtotal: 30.0) }
      within_tenant { create(:payment, order: order, amount: 10.0) }

      payment = within_tenant { build(:payment, order: order, amount: 20.0) }

      expect(payment).to be_valid
    end
  end

  describe "scopes" do
    it "filters successful and refunded payments" do
      order = within_tenant { create(:order, :open, business: business, total: 30.0, subtotal: 30.0) }
      ok = within_tenant { create(:payment, order: order, amount: 10.0) }
      refunded = within_tenant { create(:payment, order: order, amount: 5.0, status: "refunded") }

      expect(order.payments.successful.pluck(:id)).to eq([ ok.id ])
      expect(order.payments.refunded.pluck(:id)).to eq([ refunded.id ])
    end
  end

  describe "money rounding" do
    let(:order) do
      within_tenant { create(:order, :open, business: business, total: 30.0, subtotal: 30.0) }
    end

    it "quantizes a half-cent amount on assignment" do
      payment = within_tenant { build(:payment, order: order, amount: 10.005) }

      expect(payment.amount).to eq(10.01)
    end

    it "quantizes the value the balance validation checks, not the raw param" do
      # The column would store 30.01, so letting the unrounded 30.005 through the
      # balance check would accept a payment the row does not actually contain.
      over = within_tenant { build(:payment, order: order, amount: 30.005) }

      expect(over).not_to be_valid
      expect(over.errors[:amount]).to include("não pode exceder o saldo restante do pedido")
    end

    it "accepts a half-cent payment that rounds onto the balance" do
      settled = within_tenant { build(:payment, order: order, amount: 29.995) }

      expect(settled).to be_valid

      expect { within_tenant { settled.save! } }.to change(Payment, :count).by(1)
      expect(settled.reload.amount).to eq(30.0)
    end

    it "rounds a negative amount away from zero before rejecting it" do
      payment = within_tenant { build(:payment, order: order, amount: -10.005) }

      expect(payment).not_to be_valid
    end

    it "rejects a non-numeric amount instead of raising" do
      payment = within_tenant { build(:payment, order: order, amount: "not-a-number") }

      expect(payment).not_to be_valid
      expect(payment.errors[:amount]).to be_present
    end

    it "keeps the in-memory row sum equal to the SQL sum for half-cent payments" do
      within_tenant do
        create(:payment, order: order, amount: 10.005)
        create(:payment, order: order, amount: 10.005)
      end

      payments = within_tenant { order.payments.reload.to_a }

      # Summing the Ruby rows must land on the same number the database sums:
      # 10.01 + 10.01, never 10.005 + 10.005.
      expect(payments.sum(&:amount)).to eq(20.02)
      expect(within_tenant { order.payments.sum(:amount) }).to eq(20.02)
    end

    it "rounds refunded legs with the same policy" do
      payment = within_tenant { create(:payment, order: order, amount: 5.005, status: "refunded") }

      expect(payment.reload.amount).to eq(5.01)
    end
  end
end
