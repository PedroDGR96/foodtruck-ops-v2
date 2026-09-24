class BentoHistory
  DEFAULT_LIMIT = 20
  CONTENT_LIMIT = 800

  def self.call(limit: DEFAULT_LIMIT, content_limit: CONTENT_LIMIT, excluding_id: nil)
    scope = BentoMessage.where(role: %w[user assistant])
                        .where("btrim(content) <> ''")
    scope = scope.where.not(id: excluding_id) if excluding_id

    rows = scope.order(created_at: :desc, id: :desc)
                       .limit(limit)
                       .to_a
                       .reverse
                       .reject { |message| message.content.strip.blank? }

    rows.map do |message|
      { role: message.role, content: message.content.truncate(content_limit) }
    end
  end
end
