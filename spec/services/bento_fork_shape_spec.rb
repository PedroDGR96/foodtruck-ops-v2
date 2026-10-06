require "rails_helper"

RSpec.describe BentoForkShape do
  it "names the jealousy fork when a third party is named" do
    expect(described_class.call("o spacebunny tambem esta apaixonado por ti")).to eq("jealousy")
    expect(described_class.call("e se fosse outro homem?")).to eq("jealousy")
  end

  it "names the confirm_truth fork when he asks for a promise or the truth" do
    expect(described_class.call("jura-me que isso e verdade")).to eq("confirm_truth")
    expect(described_class.call("confirma-me isso")).to eq("confirm_truth")
  end

  it "names the permission fork when he asks her to do something" do
    expect(described_class.call("podes fazer isso?")).to eq("permission")
  end

  it "names the reassurance fork when he asks whether she loves him" do
    expect(described_class.call("ainda me amas?")).to eq("request_reassurance")
  end

  # A miss must cost precision, never coverage: the caller falls back to
  # showing her recent entries of any shape.
  it "falls back to other for anything unrecognised" do
    expect(described_class.call("o que comeste ao pequeno almoco?")).to eq("other")
    expect(described_class.call("")).to eq("other")
    expect(described_class.call(nil)).to eq("other")
  end

  # Jealousy is the broadest trigger, so it is tested first. If it ran last, a
  # message that both flatters and threatens ("ainda me amas? diz-me que nao
  # existe noutro") would be graded as reassurance and she would never see the
  # jealousy entries -- which are the ones that matter most there.
  it "prefers jealousy over the other shapes when several match" do
    text = "outro homem e tu -- ainda me amas?"

    expect(described_class.call(text)).to eq("jealousy")
  end

  it "never returns a shape outside the vocabulary" do
    shapes = [
      "outro", "jura", "podes", "ainda me amas", "qualquer coisa", "", "x" * 200
    ].map { |t| described_class.call(t) }

    expect(shapes.uniq - BentoConsequenceLedger::SHAPES).to be_empty
  end
end
