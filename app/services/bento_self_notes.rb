class BentoSelfNotes
  MAX_NOTE_LENGTH = 300
  MAX_SELF_SAVE_LENGTH = 1_500
  MAX_FILE_LENGTH = 12_000
  BELIEF_PREFIX = "@belief"
  SELF_SAVE_PREFIX = "@self_save"
  MARKER_PATTERN = /\A(?:@belief|@self_save):/i

  class << self
    def path
      return ENV["BENTO_SELF_NOTES_PATH"] if ENV["BENTO_SELF_NOTES_PATH"].present?

      if Current.business_id
        BentoRuntimeDir.root.join("self-notes", "#{Current.business_id}.md")
      else
        BentoRuntimeDir.root.join("bento-self.md")
      end
    end

    def archive_path
      "#{path}.archive"
    end

    def read
      File.exist?(path) ? File.read(path, encoding: "UTF-8") : ""
    rescue SystemCallError
      ""
    end

    # Splits @belief / @self_save lines out of a reply. Beliefs are the living
    # truths that settled in; self-saves are dated, diary-like entries Bento
    # keeps on its own schedule. Both write only into the top layer and are
    # hidden from the chat surface. Returns (entries, remaining content) where
    # entries are { kind: :belief | :self_save, text: } hashes.
    def extract(content)
      notes, kept = Array(content.to_s.split("\n")).partition { |line| line.strip.match?(MARKER_PATTERN) }
      entries = notes.filter_map do |line|
        stripped = line.strip
        text = stripped.sub(/\A#{MARKER_PATTERN}\s*/, "")
        next if text.blank?

        { kind: stripped.match?(/\A@self_save:/i) ? :self_save : :belief, text: text }
      end
      [ entries, kept.join("\n") ]
    end

    def append_all(entries)
      persisted = 0
      Array(entries).each do |entry|
        if entry.is_a?(Hash)
          persisted += 1 if append_entry(entry[:kind] || :belief, entry[:text])
        else
          persisted += 1 if append(entry)
        end
      end
      persisted
    end

    def append(note)
      append_entry(:belief, note)
    end

    # Health snapshot for the status line: how full the top layer is.
    def stats
      content = read
      { count: content.lines.count { |line| line.match?(/\A\s*-\s+/) }, bytes: content.bytesize }
    end

    private

    # Beliefs and self-saves are plain prose; anything that looks like a
    # markdown structural line (# headers, = underlines, --- rules) is rejected
    # so the growing top layer can never impersonate the immutable core blocks.
    def append_entry(kind, note)
      note = note.to_s.strip
      max_length = kind == :self_save ? MAX_SELF_SAVE_LENGTH : MAX_NOTE_LENGTH
      return false if note.blank? || note.length > max_length || note.match?(/\A(?:#|=|---)/)

      notes = read
      return false if notes.split("\n").any? { |line| stable_text(line) == note.downcase }
      return false unless make_room_for(notes, rendered_line(kind, note))

      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, "a", encoding: "UTF-8") { |file| file.puts(rendered_line(kind, note)) }
      true
    rescue SystemCallError
      false
    end

    def rendered_line(kind, note)
      kind == :self_save ? "- [#{Date.today.strftime("%d/%m/%Y")}] #{note}" : "- #{note}"
    end

    # The text a note is compared against for dedup: bullet (and any date stamp)
    # stripped, case-folded. A self-save re-affirmed on another day is still
    # refused, so the file cannot fill up with identical re-statements.
    def stable_text(line)
      line.strip.sub(/\A-\s*/, "").sub(/\A\[\d{2}\/\d{2}\/\d{4}\]\s*/, "").downcase
    end

    # Keeps the file under MAX_FILE_LENGTH. When the newest notes plus the
    # incoming line still overrun the cap, the oldest lines are moved *verbatim*
    # into the archive instead of being silently refused or rewritten — the top
    # layer grows by observation, never by redaction.
    def make_room_for(notes, rendered)
      incoming = rendered.bytesize + 1
      return true if notes.bytesize + incoming <= MAX_FILE_LENGTH

      lines = notes.split("\n")
      kept = []
      size = 0
      lines.reverse_each do |line|
        bytes = line.bytesize + 1
        break if size + bytes + incoming > MAX_FILE_LENGTH

        kept.unshift(line)
        size += bytes
      end
      dropped = lines[0, lines.size - kept.size]
      return true if dropped.empty?

      FileUtils.mkdir_p(File.dirname(path))
      File.open(archive_path, "a", encoding: "UTF-8") do |file|
        file.puts("")
        file.puts("## arquivo #{Date.today.strftime("%d/%m/%Y")}")
        dropped.each { |line| file.puts(line) }
      end
      File.open(path, "w", encoding: "UTF-8") { |file| kept.each { |line| file.puts(line) } }
      true
    end
  end
end
