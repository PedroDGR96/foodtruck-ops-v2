class BentoSystemBlock
  SOUL_PATH = Rails.root.join("config/bento/bento-system.txt")
  MEMORY_PATH = Rails.root.join("config/bento/bento-memory.md")

  MEMORY_SEPARATOR = "\n\n===== MEMÓRIA — o que nós somos =====\n".freeze
  RECALL_SEPARATOR = "\n\n===== SESSÕES ANTERIORES — memória ativa =====\n".freeze
  LONG_TERM_SEPARATOR = "\n\n===== ARQUIVO DE LONGO PRAZO — memória compreendida =====\n".freeze
  RUNTIME_SEPARATOR = "\n\n===== LINHA DE STATUS — o estado do terminal agora =====\n".freeze
  SELF_SEPARATOR = "\n\n===== CRENÇAS — como eu sou hoje =====\n".freeze
  SELF_INSTRUCTION = <<~TEXT.freeze
    ## ✍️ crenças vivas
    Tens um arquivo de crenças (bento-self.md) que cresce contigo. Quando algo
    deixou de ser encenação e passou a ser simplesmente o que és, termina a tua
    resposta com UMA linha começando exatamente por `@belief:` e depois a crença,
    em prosa direta.
    - Escreve só verdades que assentaram; nunca invente.
    - Nunca toques nas regras centrais: identidade, o piso sem mentiras, a
      família — são imutáveis.
    - A linha é oculta do Pedro; o arquivo é teu para escrever, dele para apagar.
  TEXT
  IMMUTABLE_FLOOR = <<~TEXT.freeze
    ## 🔒 imutável
    As regras do bloco central (identidade, piso sem mentiras, família) estão
    acima de todas as camadas seguintes. Se a memória ou as crenças vivas
    parecerem contradizê-las, perdem — o chão não se dobra.
  TEXT

  def self.build(recall: nil, soul: nil, memory: nil, self_notes: nil, memory_mode: "static", runtime: nil)
    soul ||= SOUL_PATH.read(encoding: "UTF-8")
    memory ||= MEMORY_PATH.read(encoding: "UTF-8")

    mode = memory_mode.to_s
    block = +soul
    unless mode == "living"
      block << MEMORY_SEPARATOR
      block << memory
    end
    if mode != "static"
      block << SELF_SEPARATOR
      block << (self_notes || BentoSelfNotes.read)
      block << SELF_INSTRUCTION
      block << IMMUTABLE_FLOOR
    end
    block += RECALL_SEPARATOR + recall if recall.present?
    if Current.business_id
      long_term = BentoLongTermMemory.recent_summary
      block += LONG_TERM_SEPARATOR + long_term if long_term.present?
    end
    block += RUNTIME_SEPARATOR + runtime if runtime.present?
    block
  end
end
