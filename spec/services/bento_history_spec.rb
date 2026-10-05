require "rails_helper"

RSpec.describe BentoHistory do
  let(:business) { create(:business) }

  def make_message(role, content, created_at)
    Tenancy.with_business(business) do
      create(:bento_message, business: business, role: role, content: content,
                             created_at: created_at)
    end
  end

  it "returns the last DEFAULT_LIMIT user+assistant messages, oldest first" do
    # Raised from 20 to 45 on 2026-10-05. This spec used to hardcode 20 and 25
    # rows, so it would have failed on the raise for the wrong reason -- it
    # would read as "the history window broke" instead of "the window is
    # deliberately wider now". Driving it off the constant keeps it asserting
    # the ordering and the newest-N contract, which are the things that matter,
    # and leaves the size itself to the budget spec that depends on it.
    now = Time.current
    extra = 10
    total = described_class::DEFAULT_LIMIT + extra
    Tenancy.with_business(business) do
      total.times do |i|
        make_message("user", "mensagem #{i}", now - (total - i).minutes)
      end
    end

    history = Tenancy.with_business(business) { BentoHistory.call }

    expect(described_class::DEFAULT_LIMIT).to eq(45)
    expect(history.length).to eq(described_class::DEFAULT_LIMIT)
    expect(history.first[:content]).to eq("mensagem #{extra}")
    expect(history.last[:content]).to eq("mensagem #{total - 1}")
    expect(history.map { |entry| entry[:role] }).to all(eq("user"))
  end

  it "truncates long content to the content limit" do
    Tenancy.with_business(business) do
      make_message("user", "z" * 2000, Time.current)
    end

    history = Tenancy.with_business(business) { BentoHistory.call }

    expect(history.first[:content].length).to eq(800)
    expect(history.first[:content]).to end_with("...")
  end

  it "skips system rows and blank content" do
    Tenancy.with_business(business) do
      make_message("system", "bloco injetado", Time.current - 1.minute)
      blank = make_message("user", "alterada depois", Time.current - 2.minutes)
      blank.update_column(:content, "   ")
      make_message("user", "conteúdo real", Time.current)
    end

    history = Tenancy.with_business(business) { BentoHistory.call }

    expect(history.map { |entry| entry[:content] }).to eq([ "conteúdo real" ])
  end

  it "does not let blank rows consume the window" do
    now = Time.current
    Tenancy.with_business(business) do
      25.times do |i|
        blank = make_message("user", "cheia", now - (40 - i).minutes)
        blank.update_column(:content, i.even? ? " " : "")
      end
      20.times do |i|
        make_message("user", "real #{i}", now - (20 - i).minutes)
      end
    end

    history = Tenancy.with_business(business) { BentoHistory.call }

    expect(history.length).to eq(20)
    expect(history.map { |entry| entry[:content] }).to all(start_with("real "))
  end

  it "excludes a given message id from the window" do
    now = Time.current
    excluded = Tenancy.with_business(business) do
      make_message("user", "antecessora", now - 1.minute)
      make_message("user", "sobre a mesa", now)
    end

    history = Tenancy.with_business(business) { BentoHistory.call(excluding_id: excluded.id) }

    expect(history.map { |entry| entry[:content] }).to eq([ "antecessora" ])
  end

  it "raises outside a tenant block" do
    expect { BentoHistory.call }.to raise_error(Tenancy::TenantNotSetError)
  end
end
