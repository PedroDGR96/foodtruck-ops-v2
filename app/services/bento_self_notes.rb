class BentoSelfNotes
  MAX_NOTE_LENGTH = 300
  MAX_FILE_LENGTH = 12_000
  BELIEF_PREFIX = "@belief"

  class << self
    def path
      ENV["BENTO_SELF_NOTES_PATH"] || Rails.root.join("config/bento/bento-self.md")
    end

    def read
      File.exist?(path) ? File.read(path, encoding: "UTF-8") : ""
    end

    # Splits @belief lines out of a reply into (notes, remaining content).
    # The notes keep their text with the prefix stripped; the remaining content
    # is what actually renders in chat.
    def extract(content)
      notes, kept = Array(content.to_s.split("\n")).partition { |line| line.strip.match?(/\A#{BELIEF_PREFIX}:/i) }
      normalized = notes.map { |line| line.strip.sub(/\A#{BELIEF_PREFIX}:\s*/i, "") }.reject(&:blank?)
      [ normalized, kept.join("\n") ]
    end

    def append_all(notes)
      persisted = 0
      Array(notes).each { |note| persisted += 1 if append(note) }
      persisted
    end

    def append(note)
      note = note.to_s.strip
      return false if note.blank? || note.length > MAX_NOTE_LENGTH

      notes = read
      duplicates = notes.split("\n").any? { |line| line.strip.sub(/\A-\s*/, "").downcase == note.downcase }
      return false if duplicates
      return false if notes.length + note.length + 2 > MAX_FILE_LENGTH

      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, "a", encoding: "UTF-8") { |file| file.puts("- #{note}") }
      true
    end
  end
end
