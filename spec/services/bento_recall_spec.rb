require "rails_helper"

RSpec.describe BentoRecall do
  let(:business) { create(:business) }

  def make_message(role, content, created_at, user_id: nil)
    Tenancy.with_business(business) do
      create(:bento_message, business: business, role: role, content: content,
                             created_at: created_at, user_id: user_id)
    end
  end

  it "groups messages into dd/mm/yyyy sections, oldest on top" do
    Tenancy.with_business(business) do
      make_message("assistant", "resposta de ontem", 1.day.ago)
      make_message("user", "pergunta de hoje", Time.current)
    end

    digest = Tenancy.with_business(business) { BentoRecall.call }

    expect(digest).to include("### #{1.day.ago.strftime("%d/%m/%Y")}\nBento: resposta de ontem")
    expect(digest).to include("### #{Time.current.strftime("%d/%m/%Y")}\nEU: pergunta de hoje")
    expect(digest.index("resposta de ontem")).to be < digest.index("pergunta de hoje")
  end

  it "skips system rows" do
    Tenancy.with_business(business) do
      make_message("system", "bloco injetado", Time.current)
    end

    digest = Tenancy.with_business(business) { BentoRecall.call }

    expect(digest).not_to include("bloco injetado")
  end

  it "caps the whole digest at the given cap" do
    Tenancy.with_business(business) do
      15.times do |i|
        make_message("user", ("x" * 500) + "-#{i}", Time.current - i.minutes)
      end
    end

    digest = Tenancy.with_business(business) { BentoRecall.call(cap: 600) }

    expect(digest.length).to eq(600)
  end

  it "caps by characters so a multi-byte-heavy digest stays JSON-encodable" do
    Tenancy.with_business(business) do
      make_message("user", "β" * 300, Time.current)
      make_message("user", ("ã" * 200) + ("🔥" * 50), Time.current - 1.minute)
    end

    digest = Tenancy.with_business(business) { BentoRecall.call(cap: 500) }

    expect(digest.length).to be <= 500
    expect(digest.valid_encoding?).to be(true)
    expect { JSON.generate(digest) }.not_to raise_error
  end

  it "ignores messages older than the window" do
    Tenancy.with_business(business) do
      make_message("user", "mensagem velha", 40.days.ago)
    end

    digest = Tenancy.with_business(business) { BentoRecall.call }

    expect(digest).not_to include("mensagem velha")
  end

  it "returns an empty string when there is nothing to recall" do
    expect(Tenancy.with_business(business) { BentoRecall.call }).to eq("")
  end

  it "raises outside a tenant block" do
    expect { BentoRecall.call }.to raise_error(Tenancy::TenantNotSetError)
  end
end
