require "rails_helper"

RSpec.describe BentoSelfNotes, "global and tenant layers" do
  let(:business)   { create(:business) }
  let(:other)      { create(:business) }

  around do |example|
    Dir.mktmpdir do |dir|
      original = ENV["BENTO_RUNTIME_DIR"]
      ENV["BENTO_RUNTIME_DIR"] = dir
      example.run
    ensure
      original.nil? ? ENV.delete("BENTO_RUNTIME_DIR") : ENV["BENTO_RUNTIME_DIR"] = original
    end
  end

  def write(path, text)
    path.dirname.mkpath
    path.write(text, encoding: "UTF-8")
  end

  it "reads the global beliefs AND the tenant's own notes" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(business.id), "- TENANT note\n")

    Tenancy.with_business(business) do
      combined = described_class.read_all
      expect(combined).to include("GLOBAL belief")
      expect(combined).to include("TENANT note")
    end
  end

  # The one that must never break: reading the whole glob would put one
  # tenant's conversation inside another tenant's head.
  it "never leaks another tenant's notes" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(other.id), "- OTHER TENANT SECRET\n")

    Tenancy.with_business(business) do
      combined = described_class.read_all
      expect(combined).to include("GLOBAL belief")
      expect(combined).not_to include("OTHER TENANT SECRET")
    end
  end

  it "reads global beliefs even when the tenant has no notes file" do
    write(described_class.global_path, "- GLOBAL belief\n")

    Tenancy.with_business(business) do
      expect(described_class.read_all).to include("GLOBAL belief")
    end
  end

  it "still writes a new note to the tenant file" do
    Tenancy.with_business(business) do
      described_class.append(kind: :belief, text: "written from a request")
      expect(described_class.read_file(described_class.tenant_path(business.id)))
        .to include("written from a request")
    end
  end

  it "has a global path that is NOT inside a tenant directory" do
    expect(described_class.global_path.to_s).not_to include("self-notes")
  end
end
