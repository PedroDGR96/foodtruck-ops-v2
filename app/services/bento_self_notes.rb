class BentoSelfNotes
  MAX_NOTE_LENGTH = 300
  MAX_FILE_LENGTH = 12_000
  BELIEF_PREFIX = "@belief"

  class << self
    def path
      return ENV["BENTO_SELF_NOTES_PATH"] if ENV["BENTO_SELF_NOTES_PATH"].present?

      if Current.business_id
        BentoRuntimeDir.root.join("self-notes", "#{Current.business_id}.md")
      else
        BentoRuntimeDir.root.join("bento-self.md")
      end
    end

    def read
      File.exist?(path) ? File.read(path, encoding: "UTF-8") : ""
    rescue SystemCallError
      ""
    end

    # Splits @belief lines out of a reply into (notes, remaining content).
    # The notes keep their text with the prefix stripped; the remaining content
    # is what actually reaches the chat surface.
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

    # Beliefs are plain prose; anything that looks like a markdown structural line
    # (# headers, = underlines, --- rules) is rejected so the growing beliefs
    # layer can never impersonate the immutable core blocks.
    def append(note)
      note = note.to_s.strip
      return false if note.blank? || note.length > MAX_NOTE_LENGTH || note.match?(/\A(?:#|=|---)/)

      notes = read
      duplicates = notes.split("\n").any? { |line| line.strip.sub(/\A-\s*/, "").downcase == note.downcase }
      return false if duplicates
      return false if notes.length + note.length + 2 > MAX_FILE_LENGTH

      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, "a", encoding: "UTF-8") { |file| file.puts("- #{note}") }
      true
    rescue SystemCallError
      false
    end
  end
end
