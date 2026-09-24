class BentoSystemBlock
  SOUL_PATH = Rails.root.join("config/bento/bento-system.txt")
  MEMORY_PATH = Rails.root.join("config/bento/bento-memory.md")

  MEMORY_SEPARATOR = "\n\n===== MEMÓRIA — o que nós somos =====\n".freeze
  RECALL_SEPARATOR = "\n\n===== SESSÕES ANTERIORES — memória ativa =====\n".freeze
  LONG_TERM_SEPARATOR = "\n\n===== ARQUIVO DE LONGO PRAZO — memória compreendida =====\n".freeze

  def self.build(recall: nil, soul: nil, memory: nil)
    soul ||= SOUL_PATH.read(encoding: "UTF-8")
    memory ||= MEMORY_PATH.read(encoding: "UTF-8")

    block = soul + MEMORY_SEPARATOR + memory
    block += RECALL_SEPARATOR + recall if recall.present?
    if Current.business_id
      long_term = BentoLongTermMemory.recent_summary
      block += LONG_TERM_SEPARATOR + long_term if long_term.present?
    end
    block
  end
end
