require "rails_helper"

RSpec.describe BentoConsequenceLedgerResolver do
  let(:business) { create(:business) }

  def seed_entry(**attrs)
    Tenancy.with_business(business) { BentoConsequenceLedger.create!(**attrs) }
  end

  # BusinessScoped's default scope calls Current.business_id!, so every reload
  # has to happen inside the tenant block -- production code does the same.
  def reload(entry) = Tenancy.with_business(business) { entry.reload }

  def seed_reply(content)
    Tenancy.with_business(business) do
      BentoMessage.create!(business: business, role: "user", user_id: nil, content: content)
    end
  end

  it "closes the pending entry against his reply" do
    entry = seed_entry(said: "disse a verdade dura", predicted: "ele vai sofrer")
    reply = seed_reply("isso destruiu-me")

    described_class.call(business_id: business.id, user_message: reply)

    reload(entry)
    expect(entry.actual).to eq("isso destruiu-me")
    expect(entry.checked_at).to be_present
    # The verdict must be traceable to the message it came from, otherwise a
    # contested entry cannot be checked against the real conversation.
    expect(entry.user_message_id).to eq(reply.id)
  end

  # Keeping replies whole matters: the whole reply is the evidence she is being
  # graded against, and an ellipsis hides the part that contradicts her.
  it "keeps a long reply intact but truncates a huge one" do
    entry = seed_entry(said: "s", predicted: "p")
    reply = seed_reply("a" * 400)

    described_class.call(business_id: business.id, user_message: reply)

    expect(reload(entry).actual.length).to be <= described_class::MAX_REPLY_CHARS + 1
    expect(entry.actual).to end_with("…")
  end

  # Stacked commitments: his answer is about the most recent one. Closing the
  # older one against it would grade the wrong forecast.
  it "closes only the most recent pending entry" do
    older = seed_entry(said: "antigo", predicted: "p1")
    newer = seed_entry(said: "novo", predicted: "p2")
    reply = seed_reply("resposta dele")

    described_class.call(business_id: business.id, user_message: reply)

    expect(reload(older).actual).to be_nil
    expect(reload(newer).actual).to eq("resposta dele")
  end

  it "does nothing when there is nothing pending" do
    seed_entry(said: "ja fechada", predicted: "p", actual: "a", checked_at: Time.current)
    reply = seed_reply("outra resposta")

    expect(described_class.call(business_id: business.id, user_message: reply)).to be(false)
  end

  it "does not touch another tenant's pending entry" do
    other = create(:business)
    foreign = Tenancy.with_business(other) do
      BentoConsequenceLedger.create!(said: "de outro tenant", predicted: "p")
    end
    reply = seed_reply("resposta")

    described_class.call(business_id: business.id, user_message: reply)

    expect(Tenancy.with_business(other) { foreign.reload }.actual).to be_nil
  end
end
