require "rails_helper"

RSpec.describe Token, type: :model do
  let(:business) { create(:business) }
  let(:user) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  describe ".issue!" do
    it "stamps a default expiry so a token cannot be permanent by accident" do
      token, _raw = Token.issue!(user: user, scope: "writer", name: "cli")

      expect(token.expires_at).to be_within(1.minute).of(Token::DEFAULT_TTL.from_now)
      expect(token.expired?).to be(false)
    end

    it "honours an explicit lifetime" do
      token, _raw = Token.issue!(user: user, scope: "reader", name: "cli", expires_in: 7.days)

      expect(token.expires_at).to be_within(1.minute).of(7.days.from_now)
    end

    it "mints a non-expiring token only when that is asked for explicitly" do
      token, _raw = Token.issue!(user: user, scope: "reader", name: "cli", expires_in: nil)

      expect(token.expires_at).to be_nil
      expect(token.expired?).to be(false)
    end
    it "persists a token, records the business and returns the raw value" do
      token, raw = Token.issue!(user: user, scope: "writer", name: "cli")

      expect(token).to be_persisted
      expect(token.business).to eq(business)
      expect(token.user).to eq(user)
      expect(token.scope).to eq("writer")
      expect(token.name).to eq("cli")
      expect(token.active).to be(true)
      expect(raw).to be_present
      expect(token.token_digest).to eq(Token.digest(raw))
      expect(token.token_digest).not_to eq(raw)
    end

    it "generates a digest even when none is provided" do
      token = Token.new(user: user, scope: "writer", name: "cli")
      token.save!

      expect(token.token_digest).to be_present
      expect(token.token_digest).not_to be_empty
    end

    it "rejects invalid scopes and blank names" do
      expect { Token.issue!(user: user, scope: "superuser", name: "cli") }.to raise_error(ActiveRecord::RecordInvalid)
      expect { Token.issue!(user: user, scope: "reader", name: "") }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "refuses to mint the retired admin scope" do
      # `admin` used to validate and then grant exactly what `writer` grants --
      # a scope that looked like a control and was not one. It is gone rather
      # than left as a no-op tier, so asking for it now fails loudly.
      expect(Token::SCOPES).to eq(%w[reader writer])
      expect { Token.issue!(user: user, scope: "admin", name: "cli") }.
        to raise_error(ActiveRecord::RecordInvalid, /scope/i)
      expect(Token.sufficient?("admin", "reader")).to be(false)
      expect(Token.sufficient?("admin", "writer")).to be(false)
    end
  end

  describe ".authenticate" do
    it "finds a token by its raw value" do
      token, raw = Token.issue!(user: user, scope: "writer", name: "cli")

      expect(Token.authenticate(raw)).to eq(token)
    end

    it "returns nil for blank or unknown values" do
      expect(Token.authenticate(nil)).to be_nil
      expect(Token.authenticate("")).to be_nil
      expect(Token.authenticate("not-a-real-token")).to be_nil
    end
  end

  describe ".sufficient?" do
    it "treats scope as a floor, not a string comparison" do
      expect(Token.sufficient?("writer", "reader")).to be(true)
      expect(Token.sufficient?("writer", "writer")).to be(true)
      expect(Token.sufficient?("reader", "reader")).to be(true)
    end

    it "refuses a scope below the requirement" do
      expect(Token.sufficient?("reader", "writer")).to be(false)
    end

    it "refuses an unrecognised scope rather than defaulting to permissive" do
      expect(Token.sufficient?("superuser", "reader")).to be(false)
      expect(Token.sufficient?(nil, "reader")).to be(false)
    end
  end

  describe "#expired?" do
    it "is true only when the token has an expiration in the past" do
      fresh, _raw = Token.issue!(user: user, scope: "reader", name: "cli")
      expired, _raw = Token.issue!(user: user, scope: "reader", name: "expired")
      expired.update_column(:expires_at, 1.hour.ago)

      expect(fresh.expired?).to be(false)
      expect(expired.expired?).to be(true)
    end
  end

  describe "#touch_last_used!" do
    it "updates last_used_at without reloading" do
      token, _raw = Token.issue!(user: user, scope: "reader", name: "cli")
      expect(token.last_used_at).to be_nil

      token.touch_last_used!

      expect(token.reload.last_used_at).to be_present
    end
  end
end
