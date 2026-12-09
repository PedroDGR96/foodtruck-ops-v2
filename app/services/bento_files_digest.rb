class BentoFilesDigest
  MAX_LIST = 50

  def self.call
    names = BentoFile.reorder(created_at: :desc, id: :desc)
                     .limit(MAX_LIST)
                     .pluck(:name)
    return "nenhum" if names.empty?

    "· #{names.join("\n· ")}"
  end
end
