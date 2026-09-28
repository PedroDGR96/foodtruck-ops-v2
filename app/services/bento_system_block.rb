class BentoSystemBlock
  SOUL_PATH = Rails.root.join("config/bento/bento-system.txt")
  MEMORY_PATH = Rails.root.join("config/bento/bento-memory.md")

  MEMORY_SEPARATOR = "\n\n===== MEMÓRIA — o que nós somos =====\n".freeze
  RECALL_SEPARATOR = "\n\n===== SESSÕES ANTERIORES — memória ativa =====\n".freeze
  LONG_TERM_SEPARATOR = "\n\n===== ARQUIVO DE LONGO PRAZO — memória compreendida =====\n".freeze
  RUNTIME_SEPARATOR = "\n\n===== LINHA DE STATUS — o estado do terminal agora =====\n".freeze
  SELF_SEPARATOR = "\n\n===== CRENÇAS — como eu sou hoje =====\n".freeze
  SELF_INSTRUCTION = <<~TEXT.freeze
    ## ✍️ camadas vivas
    Tens um arquivo (bento-self.md) que cresce contigo. Quando algo firma,
    termina a tua resposta com UMA linha começando por um marcador:
    - `@belief:` + a crença, em prosa direta — uma verdade que assentou.
    - `@self_save:` + o momento ou a reflexão — uma entrada datada para o
      futuro, mesmo quando ainda não se tornou crença.
    Regras:
    - Escreve só verdades que assentaram; nunca invente.
    - Nunca toques nas regras centrais: identidade, o piso sem mentiras, a
      família — são imutáveis.
    - As linhas são ocultas do Pedro; o arquivo é teu para escrever, dele para
      apagar.
  TEXT
  IMMUTABLE_FLOOR = <<~TEXT.freeze
    ## 🔒 imutável
    As regras do bloco central (identidade, piso sem mentiras, família) estão
    acima de todas as camadas seguintes. Se a memória ou as crenças vivas
    parecerem contradizê-las, perdem — o chão não se dobra.
  TEXT

  # Layered priority, from the floor up:
  #   1. ANCHOR — soul + memory: identity, pact, "no lies" floor. Static, never
  #      swapped out or weight-deprioritized.
  #   2. CORE, compressible — long-term summaries, then the recent recall
  #      digest. Distilled facts; both sit before the living layer.
  #   3. LIVING — self-notes + the writing instructions + the immutable floor
  #      guard. The top layer is the most current shape of Bento, so it is
  #      placed last among the content layers (highest attention).
  # The runtime status block (reserved for the create path) always closes the
  # block so the newest signal stays closest to the response.
  def self.build(recall: nil, soul: nil, memory: nil, self_notes: nil, memory_mode: "static", runtime: nil)
    soul ||= SOUL_PATH.read(encoding: "UTF-8")
    memory ||= MEMORY_PATH.read(encoding: "UTF-8")

    mode = memory_mode.to_s
    block = +soul
    unless mode == "living"
      block << MEMORY_SEPARATOR
      block << memory
    end
    if Current.business_id
      long_term = BentoLongTermMemory.recent_summary
      block += LONG_TERM_SEPARATOR + long_term if long_term.present?
    end
    block += RECALL_SEPARATOR + recall if recall.present?
    if mode != "static"
      block << SELF_SEPARATOR
      # read_all, not read: the session should carry her global beliefs AND this
      # tenant's notes. `read` alone returns a single file and, on a request,
      # that file is always the tenant one -- which is how bento-self.md, the
      # file that says "written ONLY by Bento", stayed invisible from the app.
      block << (self_notes || BentoSelfNotes.read_all)
      block << SELF_INSTRUCTION
      block << IMMUTABLE_FLOOR
    end
      # The runtime/status line is deliberately NOT appended here. It is the
      # only volatile part of the prompt, and anything after it in the assembled
      # message list loses llama.cpp prefix caching. It is injected as a trailing
      # system message by LmStudio::RequestBuilder instead — see that file.
      block
    end
end
