require "rails_helper"

RSpec.describe BentoDiaryLine do
  it "skips exported sync lines" do
    expect(described_class.parse("- 12:30 [sync] EU (web): já está no Postgres")).to be_nil
  end

  it "parses both road user prefixes exactly" do
    expect(described_class.parse("- 08:00 EU (road): cobrar fornecedor"))
      .to eq(described_class::Entry.new(role: "user", content: "cobrar fornecedor"))
    expect(described_class.parse("- 08:01 [street] EU: resumo do dia"))
      .to eq(described_class::Entry.new(role: "user", content: "resumo do dia"))
  end

  it "parses Bento assistant lines" do
    expect(described_class.parse("- 08:02 Bento: três entregas hoje"))
      .to eq(described_class::Entry.new(role: "assistant", content: "três entregas hoje"))
  end

  it "maps other authored lines to system content" do
    expect(described_class.parse("- 08:03 Relator: fechamento"))
      .to eq(described_class::Entry.new(role: "system", content: "fechamento"))
  end

  it "ignores blank, unknown, and empty lines" do
    expect(described_class.parse("")).to be_nil
    expect(described_class.parse("sem timestamp")).to be_nil
    expect(described_class.parse("- 08:04")).to be_nil
    expect(described_class.parse("- 08:05 Relator:")).to be_nil
  end
end
