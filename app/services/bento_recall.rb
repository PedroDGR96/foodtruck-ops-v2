class BentoRecall
  def self.call(days: 30, cap: 6000)
    new(days: days, cap: cap).call
  end

  def initialize(days:, cap:)
    @days = days
    @cap = cap
  end

  # Tenant-scoped digest of recent chat: `### dd/mm/yyyy` sections, oldest on
  # top, user/assistant lines labeled, system rows (injected blocks) skipped.
  # Mirrors the daemon's _recall(30, 6000) — whole-digest cap, not per section.
  def call
    messages = BentoMessage.where(created_at: @days.days.ago..).order(:created_at, :id)

    sections = messages.group_by { |message| message.created_at.to_date }.filter_map do |date, rows|
      body = rows.filter_map { |message| render_line(message) }.join("\n")
      next if body.empty?

      "### #{date.strftime("%d/%m/%Y")}\n#{body}"
    end

    # Cap by characters, never bytes: a byte-sliced join could split a UTF-8
    # char and make the digest un-JSON-encodable down the line.
    sections.join("\n\n").truncate(@cap, omission: "")
  end

  private

  def render_line(message)
    case message.role
    when "user" then "EU: #{message.content}"
    when "assistant" then "Bento: #{message.content}"
    end
  end
end
