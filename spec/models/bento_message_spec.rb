require "rails_helper"

RSpec.describe BentoMessage, type: :model do
  let(:business) { create(:business) }

  describe "validations" do
    it "rejects an unknown role" do
      Tenancy.with_business(business) do
        message = build(:bento_message, business: business, role: "overlord")

        expect(message).not_to be_valid
        expect(message.errors[:role]).to be_present
      end
    end

    it "accepts the user/assistant/system roles" do
      Tenancy.with_business(business) do
        %w[user assistant system].each do |role|
          message = build(:bento_message, business: business, role: role, user: nil,
                                          content: role == "assistant" ? "resposta" : "oi")
          expect(message).to be_valid
        end
      end
    end

    it "requires content" do
      Tenancy.with_business(business) do
        message = build(:bento_message, business: business, content: nil)

        expect(message).not_to be_valid
        expect(message.errors[:content]).to be_present
      end
    end
  end

  describe "associations" do
    it "belongs to an optional user" do
      user = Tenancy.with_business(business) { create(:user, business: business) }

      user_message = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", user: user)
      end
      assistant_message = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "assistant", user: nil)
      end

      expect(user_message.user).to eq(user)
      expect(assistant_message.user).to be_nil
    end
  end

  describe ".recent" do
    it "returns messages within the window and excludes older ones" do
      fresh = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", created_at: 5.days.ago)
      end
      stale = Tenancy.with_business(business) do
        create(:bento_message, business: business, role: "user", created_at: 45.days.ago,
                               content: "uau")
      end

      recent = Tenancy.with_business(business) { BentoMessage.recent.to_a }

      expect(recent).to include(fresh)
      expect(recent).not_to include(stale)
    end
  end

  describe "tenant scoping" do
    it "does not leak records from other businesses" do
      other = create(:business)
      Tenancy.with_business(other) do
        create(:bento_message, business: other, role: "user")
      end

      Tenancy.with_business(business) do
        expect(BentoMessage.count).to eq(0)
      end
    end
  end
end
