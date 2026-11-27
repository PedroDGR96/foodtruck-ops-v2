class BentoMemoryCompactor
  INPUT_CAP = 20_000
  SUMMARY_CAP = BentoMemoryConfig::SUMMARY_CAP

  def self.call(business)
    new(business).call
  end

  def initialize(business)
    @business = business
  end

  def call
    Tenancy.with_business(@business) do
      watermark = watermark_value
      groups = eligible_groups
      result = { archived: 0, skipped: 0 }

      groups.each_key do |period|
        with_period_lock(period) do
          rows = rows_for_period(period)
          if rows.empty? || archive_exists?(period) || rows.map(&:created_at).max <= watermark
            result[:skipped] += 1
            next
          end

          summary = summarize(rows)
          if summary.blank?
            result[:skipped] += 1
            next
          end

          if archive(period, rows, summary)
            result[:archived] += 1
          else
            result[:skipped] += 1
          end
        end
      end

      result
    end
  end

  private

  def eligible_groups
    BentoMessage.where(role: %w[user assistant], created_at: ...BentoMemoryConfig::RETENTION_DAYS.days.ago)
                 .order(:created_at, :id)
                 .to_a
                 .group_by { |message| message.created_at.to_date.beginning_of_month }
  end

  def rows_for_period(period)
    # `period` is a Date (see eligible_groups), so `period.end_of_month` is the
    # Date 2025-08-31 -- midnight, NOT end of day. Using it as an inclusive
    # range bound compiled to BETWEEN '2025-08-01' AND '2025-08-31 00:00:00',
    # which silently discarded every message written after midnight on the last
    # day of the month.
    #
    # That is not a rare edge: a message at 19:48 on the 31st is invisible, so a
    # whole final day of every month was skipped. `eligible_groups` grouped those
    # messages into the period, `rows_for_period` then returned [] for it, and
    # the period was counted as `skipped` rather than archived. Her long-term
    # memory was quietly going uncompacted at month boundaries while the call
    # still reported success (archived: 0, skipped: 1).
    #
    # Half-open A...B, where B is the START of the next month, is exact and has no
    # last-day arithmetic to get wrong.
    BentoMessage.where(role: %w[user assistant], created_at: period.beginning_of_month...period.next_month)
                 .where("created_at < ?", BentoMemoryConfig::RETENTION_DAYS.days.ago)
                 .order(:created_at, :id)
                 .to_a
  end

  def with_period_lock(period)
    connection = ActiveRecord::Base.connection
    lock_key = nil
    lock_key = connection.quote("bento-memory:#{@business.id}:#{period.to_date.iso8601}")
    connection.execute("SELECT pg_advisory_lock(hashtextextended(#{lock_key}, 0))")
    yield
  ensure
    connection&.execute("SELECT pg_advisory_unlock(hashtextextended(#{lock_key}, 0))")
  end

  def archive_exists?(period)
    BentoLongTermMemory.where(period: period.end_of_month).exists?
  end

  def summarize(rows)
    body = render_body(rows)
    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(
      model: "bento-mvp",
      messages: [ { role: "user", content: prompt(body) } ],
      max_tokens: 800,
      temperature: 0.2
    )
    return "" unless reply.success?

    reply.body.dig("choices", 0, "message", "content").to_s.strip.truncate(SUMMARY_CAP, omission: "")
  rescue StandardError
    ""
  end

  def archive(period, rows, summary)
    pruned_through = rows.map(&:created_at).max
    body = render_body(rows)
    # Do not discard source rows when the durable copy is only a prefix. The
    # summary may be useful for recall, but it cannot replace missing evidence.
    # A later policy can introduce chunked archives; until then, retain the
    # originals and let archive_exists? make the partial archive idempotent.
    complete_archive = !body.end_with?(TRUNCATION_NOTICE)
    ids = rows.map(&:id)

    BentoMessage.transaction(requires_new: true) do
      BentoLongTermMemory.create!(
        business: @business,
        period: period.end_of_month,
        summary: summary,
        body: body,
        pruned_through: pruned_through
      )
      if complete_archive
        BentoMessage.where(id: ids).delete_all
        BentoSyncState.advance(watermark_key, pruned_through.iso8601)
      end
    end
    true
  rescue ActiveRecord::RecordNotUnique
    false
  end

  # Appended when the rendered source was longer than INPUT_CAP. Without it the
  # archived `body` looks like a complete transcript and is not: a real month of
  # Bento's traffic is ~1.2M characters against a 20_000 cap, so the copy is
  # ~1.6% of the original. The source rows are retained whenever this marker is
  # present; the notice still makes the archive honest if a reader sees it.
  TRUNCATION_NOTICE = "\n\n[TRUNCADO — o texto-fonte excedeu o limite do arquivo; esta é uma cópia parcial]"

  def render_body(rows)
    rendered = rows.each_with_object(+"") do |message, body|
      body << "### #{message.created_at.strftime('%d/%m/%Y')}\n"
      body << "#{message.role == 'user' ? 'EU' : 'Bento'}: #{message.content}\n\n"
    end

    return rendered if rendered.length <= INPUT_CAP

    rendered[0, INPUT_CAP - TRUNCATION_NOTICE.length].rstrip + TRUNCATION_NOTICE
  end

  def prompt(body)
    "Resuma em português brasileiro esta memória em bullets claros, preservando fatos, decisões, tarefas e contexto. Seja conciso.\n\n#{body}"
  end

  def watermark_key
    "compaction_watermark:#{@business.id}"
  end

  def watermark_value
    value = BentoSyncState.fetch(watermark_key)
    value ? Time.iso8601(value) : Time.at(0)
  end
end
