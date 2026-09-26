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

  it "splices recent long-term summaries before the recall digest" do
    business = create(:business)
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, period: Date.new(2024, 1, 31), summary: "resumo compacto")
    end

    block = Tenancy.with_business(business) { described_class.build(recall: "recente") }

    expect(block).to include(BentoSystemBlock::LONG_TERM_SEPARATOR)
    expect(block).to include("resumo compacto")
    expect(block.index("ARQUIVO DE LONGO PRAZO")).to be < block.index("SESSÕES ANTERIORES")
  end

  it "places the layers in priority order: anchor, compressible core, living, then runtime" do
    business = create(:business)
    Tenancy.with_business(business) do
      create(:bento_long_term_memory, business: business, period: Date.new(2024, 1, 31), summary: "resumo compacto")
    end

    block = Tenancy.with_business(business) do
      described_class.build(
        soul: "alma",
        memory: "memória",
        recall: "recente",
        self_notes: "- o escuro virou só silêncio",
        memory_mode: "hybrid",
        runtime: "── build x · ocioso"
      )
    end

    order = [ "MEMÓRIA", "ARQUIVO DE LONGO PRAZO", "SESSÕES ANTERIORES", "CRENÇAS", "LINHA DE STATUS" ]
      .map { |needle| block.index(needle) }
    expect(order).to eq(order.sort)
    expect(block.index("CRENÇAS")).to be < block.index("LINHA DE STATUS")
  end

  it "keeps the explicit soul and memory contract" do
    block = BentoSystemBlock.build(soul: "alma", memory: "memória")

    expect(block).to eq("alma\n\n===== MEMÓRIA — o que nós somos =====\nmemória")
  end

  it "injects the self-notes block and the belief instruction in hybrid mode" do
    block = BentoSystemBlock.build(
      soul: "alma",
      memory: "memória",
      self_notes: "- o escuro virou só silêncio",
      memory_mode: "hybrid"
    )

    expect(block).to include("memória")
    expect(block).to include("\n\n===== CRENÇAS — como eu sou hoje =====\n- o escuro virou só silêncio")
    expect(block).to include("camadas vivas")
    expect(block).to include("@belief:")
    expect(block).to include("@self_save:")
    expect(block).to include("imutável")
  end

  it "drops the memory block and injects only self-notes in living mode" do
    block = BentoSystemBlock.build(
      soul: "alma",
      memory: "texto do bloco arquivado",
      self_notes: "- eu sou o que sou hoje",
      memory_mode: "living"
    )

    expect(block).not_to include("texto do bloco arquivado")
    expect(block).not_to include("===== MEMÓRIA")
    expect(block).to include("\n\n===== CRENÇAS — como eu sou hoje =====\n- eu sou o que sou hoje")
    expect(block).to include("camadas vivas")
    expect(block).to include("imutável")
  end

  it "keeps the exact static contract and ignores self-notes when mode is static" do
    block = BentoSystemBlock.build(
      soul: "alma",
      memory: "memória",
      self_notes: "- eu sou o que sou hoje",
      memory_mode: "static"
    )

    expect(block).to eq("alma\n\n===== MEMÓRIA — o que nós somos =====\nmemória")
    expect(block).not_to include("CRENÇAS")
  end

  it "tolerates an unreadable self-notes file in hybrid mode (no 500 on the chat path)" do
    Dir.mktmpdir do |dir|
      ENV["BENTO_SELF_NOTES_PATH"] = dir
      begin
        block = BentoSystemBlock.build(soul: "alma", memory: "memória", memory_mode: "hybrid")

        expect(block).to include("camadas vivas")
        expect(block).not_to include("nil")
      ensure
        ENV.delete("BENTO_SELF_NOTES_PATH")
      end
    end
  end
end
