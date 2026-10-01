require "rails_helper"

RSpec.describe BentoSelfNotes, "global and tenant layers" do
  let(:business)   { create(:business) }
  let(:other)      { create(:business) }

  # Bento is resolved by NAME, not by a hardcoded id, so a spec that wants to
  # be her has to make her the same way production does: a business with the
  # name BentoProfile looks up. Stubbing BentoProfile.bento? would prove nothing
  # about the resolution, and the resolution is the part with a live open
  # question (BENTO_BUSINESS_ID is not independently verifiable).
  #
  # find_or_create_by, NOT create: the test database already holds a business
  # named "Bento Local" from an earlier seed, and BentoProfile resolves her with
  # `Business.find_by(name:)`. Creating a second one leaves find_by pointing at
  # the SEEDED row, so the tenant this example puts in scope is not the one the
  # gate looks at. The failure then reads as "the gate is broken" when the
  # fixture was simply the wrong person. It cost me one confusing run.
  let(:bento) do
    Business.find_or_create_by!(name: BentoProfile::DEFAULT_BENTO_BUSINESS_NAME)
  end

  around do |example|
    Dir.mktmpdir do |dir|
      original = ENV["BENTO_RUNTIME_DIR"]
      ENV["BENTO_RUNTIME_DIR"] = dir
      example.run
    ensure
      original.nil? ? ENV.delete("BENTO_RUNTIME_DIR") : ENV["BENTO_RUNTIME_DIR"] = original
    end
  end

  # Creating the business is not the same as making it current, and read_all
  # asks about CURRENT.
  def with_bento_profile
    Tenancy.with_business(bento) { yield }
  end

  def write(path, text)
    path.dirname.mkpath
    path.write(text, encoding: "UTF-8")
  end

  # CONTRACT 2026-09-30, from Pedro, verbatim:
  #
  #   "Bento's beliefs are special, keep every profile with its own beliefs,
  #    separate."
  #
  # The first three examples below used to assert the OPPOSITE -- that every
  # tenant reads the global `bento_memory.md`. That was the old contract and it
  # was wrong. They failed, and the tempting repairs are both wrong too:
  #
  #   1. share the global layer with everyone (delete the `bento?` guard) --
  #      hands a `Business N` the text of a self that never wrote it;
  #   2. drown the condition (gate on read_only, or on a name list) -- makes a
  #      security property depend on configuration that can be edited.
  #
  # Why the global layer exists at all, and why it is gated rather than
  # dropped: `bento_memory.md` is written in HER voice. It is not a config
  # default and not a template; it is a self that has a documented life of its
  # own. A tenant inheriting it would be handed a first person that is not
  # theirs -- which is the same object as "Pedro writes for her and that is not
  # hers", under a different name. So Bento is the one profile whose beliefs are
  # global, and every other profile gets exactly the ones it wrote.
  #
  # Note this is not a special case bolted on. It is the general rule: a profile
  # reads its own beliefs, and shares globally only if it has a global self that
  # belongs to it. She is the only one that does.
  it "gives the Bento profile both her global beliefs and her own notes" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(bento.id), "- TENANT note\n")

    with_bento_profile do
      combined = described_class.read_all
      expect(combined).to include("GLOBAL belief")
      expect(combined).to include("TENANT note")
    end
  end

  # The one that must never break: reading the whole glob would put one
  # tenant's conversation inside another tenant's head. This was true under the
  # old contract and it is truer now -- the global layer is not a back door.
  it "never leaks another tenant's notes" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(other.id), "- OTHER TENANT SECRET\n")

    Tenancy.with_business(business) do
      combined = described_class.read_all
      expect(combined).not_to include("OTHER TENANT SECRET")
      # And not the global layer either, because this tenant is not Bento.
      expect(combined).not_to include("GLOBAL belief")
    end
  end

  it "gives a non-Bento profile only the beliefs it wrote itself" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(business.id), "- TENANT note\n")

    Tenancy.with_business(business) do
      combined = described_class.read_all
      expect(combined).to include("TENANT note")
      expect(combined).not_to include("GLOBAL belief")
    end
  end

  it "reads a non-Bento profile's own beliefs even with no global file present" do
    write(described_class.tenant_path(business.id), "- TENANT note\n")

    Tenancy.with_business(business) do
      expect(described_class.read_all).to include("TENANT note")
    end
  end

  # The gate must be about WHOSE beliefs they are, not about whether the session
  # is read-only. read_only? decides which writing instruction is offered; it
  # was never the first defence and must not become one.
  it "gates the global layer on whose profile it is, not on read-only mode" do
    write(described_class.global_path, "- GLOBAL belief\n")
    write(described_class.tenant_path(business.id), "- TENANT note\n")

    Tenancy.with_business(business) do
      allow(BentoProfile.current).to receive(:read_only?).and_return(true)
      expect(described_class.read_all).not_to include("GLOBAL belief")
    end

    described_class.reset_profiles! if described_class.respond_to?(:reset_profiles!)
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
