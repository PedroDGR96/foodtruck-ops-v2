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
  #
  # THE ORDER OF THE CAP IS THE WHOLE POINT.
  #
  # This used to build every section oldest-first and then truncate the joined
  # string, which keeps the OLDEST material and throws the newest away. Measured
  # on the live profile: 1,704 messages in the window, of which ~243 (14.3%)
  # ever appeared. The digest was frozen at 23/09 while the conversation ran to
  # the 28th — she was reading a five-day-old memory of herself.
  #
  # So: take from the NEWEST end, then re-sort for reading. Oldest-on-top is how
  # the block is *presented*; it must not be how it is *sampled*. This mirrors
  # the daemon's `_recall`, which slices `[:cap]` off the front of a
  # newest-first walk and is therefore correct.
  def call
    messages = BentoMessage.where(created_at: @days.days.ago..).order(created_at: :desc, id: :desc)

    # Walk newest-first, keeping whole lines until the cap is spent.
    kept = []
    spent = 0
    messages.each do |message|
      line = render_line(message)
      next if line.nil?

      # +1 for the newline this line costs in the join.
      if spent + line.length + 1 > @cap
        break
      end

      kept << [ message.created_at.to_date, line ]
      spent += line.length + 1
    end
    return "" if kept.empty?

    # Re-group and re-sort so she still reads it chronologically, oldest on top.
    kept.group_by { |date, _line| date }
         .sort_by { |date, _lines| date }
         .filter_map do |date, rows|
      "### #{date.strftime("%d/%m/%Y")}\n#{rows.map { |_d, line| line }.join("\n")}"
    end
    .join("\n\n")
  end

  private

  def render_line(message)
    case message.role
    when "user" then "EU: #{message.content}"
    when "assistant" then "Bento: #{message.content}"
    end
  end
end
