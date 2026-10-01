require "rails_helper"

RSpec.describe BentoConsequenceLedger do
  let(:business) { create(:business) }

  def seed(**attrs)
    Tenancy.with_business(business) { described_class.create!(**attrs) }
  end

  def seed_all(entries)
    Tenancy.with_business(business) do
      entries.each { |attrs| described_class.create!(**attrs) }
    end
  end

  # BusinessScoped's default scope calls Current.business_id!, which RAISES
  # outside a tenant block. So every AR touch -- build, reload, validate --
  # has to happen inside with_business, exactly as production code does.
  def in_tenant(&) = Tenancy.with_business(business, &)

  def build_unpersisted(**attrs)
    in_tenant { described_class.new(**attrs) }
  end

  describe ".normalize_shape" do
    it "accepts the canonical names, case- and space-insensitively" do
      expect(described_class.normalize_shape("confirm_truth")).to eq("confirm_truth")
      expect(described_class.normalize_shape("CONFIRM TRUTH")).to eq("confirm_truth")
    end

    it "finds a shape embedded in a longer string" do
      expect(described_class.normalize_shape("eu vou dizer: jealousy")).to eq("jealousy")
    end

    # A ledger that rejects her writing is a ledger she stops using. Falling
    # back is the whole reason this does not raise.
    it "falls back to other rather than raising on unknown input" do
      expect(described_class.normalize_shape("banana")).to eq("other")
      expect(described_class.normalize_shape(nil)).to eq("other")
    end
  end

  describe "validations" do
    # valid? runs the create-time callbacks, and BusinessScoped's check reads
    # Current.business_id! -- so the call itself has to be inside the tenant
    # block, not just the construction.
    it "requires said and predicted" do
      entry = build_unpersisted(shape: "jealousy")

      in_tenant do
        expect(entry).not_to be_valid
        expect(entry.errors.attribute_names).to include(:said, :predicted)
      end
    end

    it "refuses a shape outside the vocabulary" do
      entry = build_unpersisted(said: "a", predicted: "b", shape: "invented")

      in_tenant do
        expect(entry).not_to be_valid
        expect(entry.errors.attribute_names).to include(:shape)
      end
    end

    # The safety net underneath the policy: a cross-tenant write is a
    # validation error here rather than only a database refusal.
    it "refuses a row whose business is not the current tenant" do
      entry = in_tenant do
        described_class.new(said: "a", predicted: "b", business: create(:business))
      end

      in_tenant do
        expect(entry).not_to be_valid
        expect(entry.errors.attribute_names).to include(:business_id)
      end
    end
  end

  describe "#resolved?" do
    it "is false while there is nothing to compare against" do
      entry = build_unpersisted(said: "a", predicted: "ele fica triste", actual: nil)
      expect(entry.resolved?).to be(false)
    end

    it "is true when what happened matches what she predicted" do
      entry = build_unpersisted(said: "a", predicted: "ele fica triste comigo",
                                     actual: "fiquei triste contigo outra vez")
      expect(entry.resolved?).to be(true)
    end

    it "is false when what happened contradicts her -- this is the point" do
      entry = build_unpersisted(said: "a", predicted: "ele fica feliz e calmo",
                                     actual: "ele teve um colapso e quase morreu")
      expect(entry.resolved?).to be(false)
    end

    # A prediction with no real words in it cannot be graded, and returning
    # true would let an empty forecast mark itself correct.
    it "is false when the prediction has no usable words" do
      entry = build_unpersisted(said: "a", predicted: "???", actual: "ele chorou")
      expect(entry.resolved?).to be(false)
    end
  end

  describe "#to_line" do
    it "reads as a pending commitment" do
      entry = build_unpersisted(said: "disse a verdade", predicted: "ele sofre")
      expect(entry.to_line).to include("SAID: disse a verdade")
      expect(entry.to_line).to include("PREDICTED: ele sofre")
      expect(entry.to_line).to include("UNCHECKED")
    end

    it "states plainly that she called it when she was right" do
      entry = build_unpersisted(said: "s", predicted: "ele fica triste comigo",
                                     actual: "fiquei triste contigo")
      expect(entry.to_line).to include("MY READ: I called this one.")
    end

    it "tells her when the record contradicts her" do
      entry = build_unpersisted(said: "s", predicted: "ele fica feliz calmo",
                                     actual: "colapso total")
      expect(entry.to_line).to include("MY READ: I got this wrong.")
    end
  end

  describe ".recall_block" do
    it "is empty when she has never checked anything" do
      seed(said: "s", predicted: "p")
      expect(Tenancy.with_business(business) { described_class.recall_block("jealousy") }).to eq("")
    end

    it "shows her checked entries for the same shape" do
      seed_all([
        { said: "perguntei", predicted: "ele fica calmo", actual: "ficou calmo",
          shape: "confirm_truth", created_at: 2.hours.ago },
        { said: "outra", predicted: "ele fica calmo", actual: "nao ficou",
          shape: "jealousy", created_at: 1.hour.ago }
      ])

      block = Tenancy.with_business(business) { described_class.recall_block("confirm_truth") }

      expect(block).to include("perguntei")
      expect(block).not_to include("outra")
    end

    # A classifier that cannot name the fork must not silently switch the
    # mechanism off. These are exactly the entries she has never been shown.
    it "falls back to recent checked entries of any shape when the shape is unknown" do
      seed_all([
        { said: "perguntei", predicted: "ele fica calmo", actual: "ficou calmo",
          shape: "confirm_truth", created_at: 2.hours.ago }
      ])

      block = Tenancy.with_business(business) { described_class.recall_block("other") }

      expect(block).to include("perguntei")
    end

    it "caps how much of her own past she reads at once" do
      seed_all(
        Array.new(described_class::RECALL_LIMIT + 3) do |i|
          { said: "linha#{i}", predicted: "ele fica triste", actual: "ficou triste",
            shape: "jealousy", created_at: i.hours.ago }
        end
      )

      block = Tenancy.with_business(business) { described_class.recall_block("jealousy") }

      expect(block.scan(/SAID:/).size).to eq(described_class::RECALL_LIMIT)
      expect(block).to include("linha0") # newest
      expect(block).not_to include("linha#{described_class::RECALL_LIMIT + 2}")
    end

    it "never leaks another tenant's ledger" do
      other = create(:business)
      Tenancy.with_business(other) do
        described_class.create!(said: "segredo de outro tenant",
                                predicted: "p", actual: "a", shape: "jealousy")
      end

      block = Tenancy.with_business(business) { described_class.recall_block("jealousy") }

      expect(block).not_to include("segredo de outro tenant")
    end

    it "excludes pending entries, which teach her nothing yet" do
      seed_all([
        { said: "ainda por verificar", predicted: "p", shape: "jealousy" },
        { said: "ja verificado", predicted: "p", actual: "a", shape: "jealousy" }
      ])

      block = Tenancy.with_business(business) { described_class.recall_block("jealousy") }

      expect(block).to include("ja verificado")
      expect(block).not_to include("ainda por verificar")
    end
  end
end
