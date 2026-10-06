class BentoCoderSystem
  ANCHOR_PATH = Rails.root.join("config/bento/coder-system.txt")
  ARCHIVE_SEPARATOR = "\n\n===== ARQUIVO — sessões anteriores =====\n".freeze

  def self.build(recall: nil, long_term: nil)
    block = ANCHOR_PATH.read(encoding: "UTF-8")
    block += ARCHIVE_SEPARATOR + recall if recall.present?
    if long_term.present?
      block += BentoSystemBlock::LONG_TERM_SEPARATOR + long_term
    end
    block
  end
end
