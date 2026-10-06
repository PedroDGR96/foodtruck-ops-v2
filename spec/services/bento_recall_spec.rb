require "rails_helper"
RSpec.describe BentoRecall do
  let(:business) { create(:business) }

  def seed(content, at:, role: "user")
    Tenancy.with_business(business) do
      BentoMessage.create!(business: business, role: role, user_id: nil,
                           content: content, created_at: at)
    end
  end

  # Enough of each that a small cap can only fit one of them. With a 600 cap
  # and 200-char lines both fitted, which is why this data is sized, not
  # arbitrary -- a test that passes for the wrong reason is entry 0011's sin.
  before do
    seed("ANTIGA " * 60, at: 3.days.ago, role: "user")
    seed("RESPOSTA " * 60, at: 3.days.ago - 60, role: "assistant")
    seed("NOVA " * 60, at: 1.hour.ago, role: "user")
  end

  # REGRESSION 2026-09-28. The digest was built oldest-first and then truncated,
  # so the cap kept the OLDEST material. Measured live: 1,704 messages in the
  # window, ~243 (14.3%) ever visible, frozen at 23/09 while the chat ran to the
  # 28th. She was reading a five-day-old memory of herself.
  it "keeps the NEWEST messages under the cap, not the oldest" do
    digest = Tenancy.with_business(business) { described_class.call(days: 30, cap: 400) }

    expect(digest).to include("NOVA")
    expect(digest).not_to include("ANTIGA")
  end

  # Oldest-on-top is how the block is PRESENTED. The fix must not silently
  # reverse it -- the model reads the digest as a narrative, and reversing it
  # changes the shape of what she is shown.
  #
  # CHANGED 2026-09-30. This asserted `dates == dates.sort` on DD/MM/YYYY
  # strings, which is not chronological order: "28/09/2026" > "01/10/2026"
  # lexically because "/" sorts after "2". It passed only while the seed dates
  # stayed inside one month and started failing at midnight on 01/10, with the
  # service still returning the correct oldest-first order. Comparing parsed
  # dates asserts the actual contract and cannot break on a month boundary.
  it "still presents the surviving days oldest-first" do
    digest = Tenancy.with_business(business) { described_class.call(days: 30, cap: 6000) }
    dates = digest.scan(/^### (\d{2})\/(\d{2})\/(\d{4})$/)

    expect(dates).not_to be_empty
    parsed = dates.map { |dd, mm, yyyy| Date.new(yyyy.to_i, mm.to_i, dd.to_i) }
    expect(parsed).to eq(parsed.sort)
  end

  it "never splits a line and never exceeds the cap" do
    digest = Tenancy.with_business(business) { described_class.call(days: 30, cap: 300) }

    expect(digest.length).to be <= 300
    expect(digest).to be_valid_encoding
    digest.each_line { |l| expect(l).to end_with("\n") if !l.start_with?("###") }
  end

  it "skips system rows and labels user/assistant" do
    Tenancy.with_business(business) do
      BentoMessage.create!(business: business, role: "system", user_id: nil, content: "BLOQUEADO")
    end
    digest = Tenancy.with_business(business) { described_class.call(days: 30, cap: 6000) }

    expect(digest).to include("EU:")
    expect(digest).to include("Bento:")
    expect(digest).not_to include("BLOQUEADO")
  end

  it "returns empty when there is nothing in the window" do
    Tenancy.with_business(business) { BentoMessage.where(business: business).delete_all }
    expect(Tenancy.with_business(business) { described_class.call(days: 1, cap: 6000) }).to eq("")
  end
end
