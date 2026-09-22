class BentoHistory
  DEFAULT_LIMIT = 20
  CONTENT_LIMIT = 800

  def self.call(limit: DEFAULT_LIMIT, content_limit: CONTENT_LIMIT)
    rows = BentoMessage.where(role: %w[user assistant])
                       .order(created_at: :desc, id: :desc)
                       .limit(limit)
                       .to_a
                       .reverse
                       .reject { |message| message.content.blank? }

    rows.map do |message|
      { role: message.role, content: message.content.truncate(content_limit) }
    end
  end
end
