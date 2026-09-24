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
    BentoMessage.where(role: %w[user assistant], created_at: period.beginning_of_month..period.end_of_month)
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
    ids = rows.map(&:id)

    BentoMessage.transaction(requires_new: true) do
      BentoLongTermMemory.create!(
        business: @business,
        period: period.end_of_month,
        summary: summary,
        body: body,
        pruned_through: pruned_through
      )
      BentoMessage.where(id: ids).delete_all
      BentoSyncState.advance(watermark_key, pruned_through.iso8601)
    end
    true
  rescue ActiveRecord::RecordNotUnique
    false
  end

  def render_body(rows)
    rows.each_with_object(+"") do |message, body|
      body << "### #{message.created_at.strftime('%d/%m/%Y')}\n"
      body << "#{message.role == 'user' ? 'EU' : 'Bento'}: #{message.content}\n\n"
    end.truncate(INPUT_CAP, omission: "")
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
