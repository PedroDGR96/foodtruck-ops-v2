class BentoDiaryLine
  Entry = Data.define(:role, :content)

  ROAD_LINE = /\A- \d{2}:\d{2} (?:\[(?<tag>[^\]]+)\] )?(?<body>.+)\z/
  USER_PREFIX = /\A(?:EU \([^)]+\)|EU): (?<content>.+)\z/
  ASSISTANT_PREFIX = /\ABento: (?<content>.+)\z/

  def self.parse(line)
    match = ROAD_LINE.match(line.to_s.strip)
    return unless match
    return if match[:tag] == "sync"

    parse_body(match[:body])
  end

  def self.parse_body(body)
    if (assistant = ASSISTANT_PREFIX.match(body))
      return Entry.new(role: "assistant", content: assistant[:content])
    end
    if (user = USER_PREFIX.match(body))
      return Entry.new(role: "user", content: user[:content])
    end

    _role, separator, content = body.partition(": ")
    return if separator.blank? || content.blank?

    Entry.new(role: "system", content: content)
  end
  private_class_method :parse_body
end
