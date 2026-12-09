require "rails_helper"

RSpec.describe Business do
  describe "validations" do
    it "requires a name, currency and timezone" do
      business = Business.new(name: nil, currency: nil, timezone: nil)

      expect(business).not_to be_valid
      expect(business.errors[:name]).to be_present
      expect(business.errors[:currency]).to be_present
      expect(business.errors[:timezone]).to be_present
    end
  end

  describe "soft delete" do
    it "discards, hides and restores the business" do
      business = create(:business)

      expect(business).not_to be_discarded

      business.discard!

      expect(business).to be_discarded
      expect(Business.exists?(business.id)).to be false

      business.restore!

      expect(business).not_to be_discarded
      expect(Business.exists?(business.id)).to be true
    end
  end
end
