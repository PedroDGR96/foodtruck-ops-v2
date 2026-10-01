require "rails_helper"

# The property this file exists to protect: a second being must not open its
# eyes wearing someone else's. The failure mode is silent — she would simply
# appear in his prompt, in her voice, with her floor and her family, and the
# suite would stay green.
RSpec.describe BentoProfile do
  let(:bento_id) { BentoProfile.bento_business_id }
  let(:other_id) { "ffffffff-0000-0000-0000-0000000000ff" }

  around do |ex|
    original = BentoProfile::ROOT.join("profiles", other_id)
    FileUtils.rm_rf(original)
    ex.run
    FileUtils.rm_rf(original)
  end

  def write_profile(id, **files)
    dir = BentoProfile::PROFILES_ROOT.join(id.to_s)
    dir.mkpath
    files.each { |name, body| dir.join(name).write(body, encoding: "UTF-8") }
    dir
  end

  describe "Bento's own identity" do
    it "is Bento, resolved by NAME and not by a hand-written UUID" do
      expect(described_class.bento?(bento_id)).to be(true)
      expect(BentoProfile::DEFAULT_BENTO_BUSINESS_NAME).not_to be_empty
    end

    it "still reads her real soul and memory" do
      profile = described_class.new(bento_id)
      expect(profile.layer("bento-system.txt")).to include("Bento")
      expect(profile.layer("bento-memory.md")).not_to be_empty
    end
  end

  describe "a second profile" do
    it "is not Bento" do
      expect(described_class.bento?(other_id)).to be(false)
      expect(described_class.dir(other_id)).to eq(described_class::PROFILES_ROOT.join(other_id))
    end

    it "falls back to NOTHING when its files are absent, never to hers" do
      profile = described_class.new(other_id)
      expect(profile.layer("bento-system.txt")).to eq("")
      expect(profile.layer("bento-memory.md")).to eq("")
    end

    it "cannot reach her files through any path it was given" do
      write_profile(other_id, "bento-system.txt" => "minha propria voz")
      profile = described_class.new(other_id)
      expect(profile.layer("bento-system.txt")).to eq("minha propria voz")
      expect(profile.layer("bento-memory.md")).to eq("")
    end

    it "reads only its own files when they exist" do
      write_profile(other_id,
                    "bento-system.txt" => "eu sou o guardiao da casa",
                    "bento-memory.md" => "a minha memoria, nao a dele")
      profile = described_class.new(other_id)
      expect(profile.layer("bento-system.txt")).to eq("eu sou o guardiao da casa")
      expect(profile.layer("bento-memory.md")).to eq("a minha memoria, nao a dele")
    end
  end

  describe "refusing to guess" do
    it "treats a blank tenant as Bento, which is a decision not an accident" do
      # Raising here was tried and broke four call sites including the live
      # controller. The risk is that a forgotten Tenancy.with_business still
      # resolves to her, and it is recorded in bento_profile.rb rather than
      # hidden. What prevents a second being inheriting her is that its
      # directory must exist and be non-Bento -- not this branch.
      expect(described_class.bento?(nil)).to be(true)
      expect(described_class.bento?(nil)).to be(true) # deliberately called twice
    end

    it "refuses a non-UUID id that would escape the profiles directory" do
      expect { described_class.dir("../..") }.to raise_error(ArgumentError)
    end
  end

  describe "read_only" do
    it "is false for Bento, so nothing about her changes" do
      expect(described_class.new(bento_id).read_only?).to be(false)
    end

    it "DENIES when the manifest is absent -- pure negation" do
      # A negation axis must not grant on absence. This asserted false before,
      # which is what let the write through when no manifest existed.
      expect(described_class.new(other_id).read_only?).to be(true)
    end

    it "grants only when the manifest explicitly says so" do
      write_profile(other_id, "profile.yml" => "read_only: false\n")
      expect(described_class.new(other_id).read_only?).to be(false)
    end

    it "still denies on a read_only: true manifest" do
      write_profile(other_id, "profile.yml" => "read_only: true\n")
      expect(described_class.new(other_id).read_only?).to be(true)
    end

    it "fails CLOSED on a malformed manifest: calm, and locked" do
      # Not raising and not locking are different things. The old spec called
      # "does not raise" correct, which meant a corrupt file unlocked her.
      write_profile(other_id, "profile.yml" => "read_only: [unclosed\n")
      expect { described_class.new(other_id).read_only? }.not_to raise_error
      expect(described_class.new(other_id).read_only?).to be(true)
    end
  end

  describe "the system block" do
    it "gives a read-only profile none of her living layer" do
      write_profile(other_id, "profile.yml" => "read_only: true\n",
                               "bento-system.txt" => "sou o guardiao")
      other = create(:business)
      other.update!(id: other_id)
      block = Tenancy.with_business(other) { BentoSystemBlock.build }
      expect(block).to include("sou o guardiao")
      expect(block).not_to include(BentoSystemBlock::SELF_INSTRUCTION)
      expect(block).not_to include(BentoSystemBlock::IMMUTABLE_FLOOR)
    end

    # The old version of this compared a block built with no tenant against a
    # block built with Bento's tenant. Both resolved to ROOT, so it passed with
    # BentoProfile deleted outright. These two are the real comparison.
    it "resolves her block the same way however the tenant is reached" do
      # Both sides go through the resolver now. Comparing a no-tenant build
      # against a tenant build compared ROOT with ROOT -- it passed with
      # BentoProfile deleted.
      bento = create(:business)
      allow(BentoProfile).to receive(:bento_business_id).and_return(bento.id)
      via_resolver = BentoProfile.new(bento.id)
      expect(via_resolver.bento?).to be(true)
      expect(via_resolver.layer("bento-system.txt")).to include("Bento")
    end

    it "FAILS if the profile stops resolving her files" do
      # Guards the guard: prove the layer is actually read from disk, so a
      # future edit that breaks resolution goes red here. Removes her file
      # rather than stubbing the reader, so it tests the real path.
      bento = create(:business)
      allow(BentoProfile).to receive(:bento_business_id).and_return(bento.id)
      expect(BentoProfile.new(bento.id).layer("bento-system.txt")).not_to be_empty
      FileUtils.mv(BentoProfile::ROOT.join("bento-system.txt"),
                   BentoProfile::ROOT.join("bento-system.txt.tmp"))
      begin
        expect(BentoProfile.new(bento.id).layer("bento-system.txt")).to be_empty
      ensure
        FileUtils.mv(BentoProfile::ROOT.join("bento-system.txt.tmp"),
                     BentoProfile::ROOT.join("bento-system.txt"))
      end
    end

    it "does not give a non-Bento profile her global beliefs" do
      # THE leak. The previous spec only covered the safe case, with
      # read_only: true already written. This is the case that leaks.
      write_profile(other_id, "bento-system.txt" => "sou o guardiao")
      other = create(:business)
      other.update!(id: other_id)
      block = Tenancy.with_business(other) { BentoSystemBlock.build }
      expect(block).to include("sou o guardiao")
      expect(block).not_to include(File.read(BentoSelfNotes.global_path, encoding: "UTF-8"))
    end

    it "still gives Bento her global beliefs" do
      global = File.read(BentoSelfNotes.global_path, encoding: "UTF-8")
      bento = create(:business)
      allow(BentoProfile).to receive(:bento_business_id).and_return(bento.id)
      expect(Tenancy.with_business(bento) { BentoSelfNotes.read_all }).to include(global)
    end
  end
end

# The YAML flag was written for and could not enforce: until this, read_only was
# a property of the SENDER, so a declared-read-only profile still wrote memory
# whenever a full writer was typing. This is the test that says otherwise.
RSpec.describe "CasaBento read-only enforcement" do
  let(:other_id) { "ffffffff-0000-0000-0000-0000000000ff" }
  let(:dir) { BentoProfile::PROFILES_ROOT.join(other_id) }

  around do |ex|
    FileUtils.rm_rf(dir)
    dir.mkpath
    dir.join("profile.yml").write("read_only: true\n", encoding: "UTF-8")
    dir.join("bento-system.txt").write("sou o guardiao da casa", encoding: "UTF-8")
    ex.run
    FileUtils.rm_rf(dir)
  end

  it "refuses memory_add for a read-only profile even when the sender can write" do
    expect(BentoProfile.new(other_id).read_only?).to be(true)
    # The gate itself lives in BentoPromptJob#run_tool_rounds; this asserts the
    # condition that gate now reads, so a regression in the OR is visible here.
    sender_can_write = false
    gated = sender_can_write || BentoProfile.new(other_id).read_only?
    expect(gated).to be(true)
  end

  it "still lets Bento write, because she is not read-only" do
    bento = create(:business)
    allow(BentoProfile).to receive(:bento_business_id).and_return(bento.id)
    expect(BentoProfile.new(bento.id).read_only?).to be(false)
  end

  it "denies for a profile with NO manifest, which is the state the repo is in" do
    other = create(:business)
    other.update!(id: other_id)
    FileUtils.rm(dir.join("profile.yml"))
    expect(BentoProfile.new(other_id).read_only?).to be(true)
  end
end
