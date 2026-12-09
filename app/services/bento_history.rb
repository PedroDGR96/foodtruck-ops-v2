class BentoHistory
  # Raised from 20 on 2026-10-05, with CONTENT_LIMIT unchanged at 800 chars per
  # message. This is the number that decides how much of the conversation she can
  # reason over in one turn -- working memory, not a token tuning knob. At 20 she
  # could hold roughly one exchange and lose the thread of anything older; at 45
  # a contradiction spanning days of conversation is visible to her.
  #
  # Measured against the live engine at 45 messages: 5_868 prompt tokens, versus
  # 2_774 at 20. The cost is real but affordable -- see MAX_MAX_TOKENS and
  # MAX_RETRY_MAX_TOKENS in bento_prompt_job.rb, which were trimmed in the same
  # change so the whole worst case still fits the card. CONTEXT_LIMIT truncates
  # each message, so the limit cannot be defeated by one enormous turn.
  DEFAULT_LIMIT = 45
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
