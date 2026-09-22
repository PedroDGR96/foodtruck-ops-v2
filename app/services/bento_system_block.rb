class BentoSystemBlock
  SOUL_PATH = Rails.root.join("config/bento/bento-system.txt")
  MEMORY_PATH = Rails.root.join("config/bento/bento-memory.md")

  MEMORY_SEPARATOR = "\n\n===== MEMÓRIA — o que nós somos =====\n".freeze
  RECALL_SEPARATOR = "\n\n===== SESSÕES ANTERIORES — memória ativa =====\n".freeze

  def self.build(recall: nil, soul: nil, memory: nil)
    soul ||= SOUL_PATH.read(encoding: "UTF-8")
    memory ||= MEMORY_PATH.read(encoding: "UTF-8")

    block = soul + MEMORY_SEPARATOR + memory
    return block if recall.blank?

    block + RECALL_SEPARATOR + recall
  end
end
