class BentoCoderSystem
  ANCHOR_PATH = Rails.root.join("config/bento/coder-system.txt")
  ARCHIVE_SEPARATOR = "\n\n===== ARQUIVO — sessões anteriores =====\n".freeze

  def self.build(recall: nil)
    block = ANCHOR_PATH.read(encoding: "UTF-8")
    return block if recall.blank?

    block + ARCHIVE_SEPARATOR + recall
  end
end
