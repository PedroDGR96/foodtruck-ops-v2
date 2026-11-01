require "rails_helper"

RSpec.describe MoneyRounding do
  describe "policy constants" do
    it "operates at cents scale" do
      expect(described_class::SCALE).to eq(2)
    end

    it "uses half-up, deliberately not banker's rounding" do
      expect(described_class::MODE).to eq(BigDecimal::ROUND_HALF_UP)
      expect(described_class::MODE).not_to eq(BigDecimal::ROUND_HALF_EVEN)
    end
  end

  describe ".round" do
    it "rounds a half-cent away from zero" do
      expect(described_class.round(0.005)).to eq(0.01)
      expect(described_class.round(0.025)).to eq(0.03)
      expect(described_class.round(0.035)).to eq(0.04)
    end

    it "rounds a negative half-cent away from zero" do
      expect(described_class.round(-0.025)).to eq(-0.03)
      expect(described_class.round(-2.675)).to eq(-2.68)
    end

    it "rounds 0.025 up where banker's rounding would round it down" do
      # ROUND_HALF_EVEN sends 0.025 to 0.02 (2 is even); half-up sends it to 0.03.
      bankers = BigDecimal("0.025").round(2, BigDecimal::ROUND_HALF_EVEN)

      expect(bankers).to eq(0.02)
      expect(described_class.round(BigDecimal("0.025"))).to eq(0.03)
    end

    it "rounds the decimal the caller typed, not its Float representation" do
      expect(described_class.round(0.1 + 0.2)).to eq(0.3)
      expect(described_class.round(2.675)).to eq(2.68)
      expect(described_class.round(0.03 / 2)).to eq(0.02)
    end

    it "accepts strings, integers and BigDecimals alike" do
      expect(described_class.round("10.005")).to eq(10.01)
      expect(described_class.round(5)).to eq(5)
      expect(described_class.round(BigDecimal("1.234"))).to eq(1.23)
    end

    it "leaves an already-rounded value untouched" do
      expect(described_class.round(10.11)).to eq(10.11)
    end

    it "returns nil for nil so numericality validation still reports it" do
      expect(described_class.round(nil)).to be_nil
    end

    it "passes non-numeric input through for validation to reject" do
      expect(described_class.round("not-a-number")).to eq("not-a-number")
      expect(described_class.round("")).to eq("")
    end
  end
end
