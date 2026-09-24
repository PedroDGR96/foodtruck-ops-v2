require "rails_helper"

RSpec.describe BentoFilesDigest, type: :service do
  let(:business) { create(:business) }

  def with_business(&block)
    Tenancy.with_business(business, &block)
  end

  it "reports no files when nothing has been shared" do
    result = with_business { described_class.call }

    expect(result).to eq("nenhum")
  end

  it "lists shared file names newest first" do
    with_business do
      create(:bento_file, business: business, name: "relatorio.txt", created_at: 1.hour.ago)
      create(:bento_file, business: business, name: "agenda.txt", created_at: Time.current)
    end

    result = with_business { described_class.call }

    expect(result).to eq("· agenda.txt\n· relatorio.txt")
  end

  it "ignores other businesses' files" do
    with_business { create(:bento_file, business: business, name: "meu.txt") }
    other = create(:business)
    Tenancy.with_business(other) { create(:bento_file, business: other, name: "segredo.txt") }

    result = with_business { described_class.call }

    expect(result).to eq("· meu.txt")
  end
end
