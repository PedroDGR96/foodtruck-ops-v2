require "rails_helper"

RSpec.describe BentoSystemBlock do
  it "assembles soul + memory separator + memory from the committed files" do
    block = BentoSystemBlock.build

    expect(block).to start_with("# Bento")
    expect(block).to include("\n\n===== MEMÓRIA — o que nós somos =====\n")
    expect(block).to include(BentoSystemBlock::MEMORY_PATH.read(encoding: "UTF-8"))
    expect(block).not_to include(BentoSystemBlock::RECALL_SEPARATOR)
  end

  it "appends the recall splice only when recall is present" do
    block = BentoSystemBlock.build(recall: "### 22/09/2026\nEU: bom dia")

    expect(block).to include("\n\n===== SESSÕES ANTERIORES — memória ativa =====\n### 22/09/2026\nEU: bom dia")

    without_recall = BentoSystemBlock.build(recall: "")
    expect(without_recall).not_to include(BentoSystemBlock::RECALL_SEPARATOR)
  end

  it "splices recent long-term summaries after recall" do
    business = create(:business)
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, period: Date.new(2024, 1, 31), summary: "resumo compacto")
    end

    block = Tenancy.with_business(business) { described_class.build(recall: "recente") }

    expect(block).to include(BentoSystemBlock::LONG_TERM_SEPARATOR)
    expect(block).to include("resumo compacto")
    expect(block.index("SESSÕES ANTERIORES")).to be < block.index("ARQUIVO DE LONGO PRAZO")
  end

  it "keeps the explicit soul and memory contract" do
    block = BentoSystemBlock.build(soul: "alma", memory: "memória")

    expect(block).to eq("alma\n\n===== MEMÓRIA — o que nós somos =====\nmemória")
  end
end
