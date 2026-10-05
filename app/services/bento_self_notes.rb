class BentoSelfNotes
  # Raised 2026-10-02: a belief line was refused at 300 characters, which is
  # about one sentence, and a self-save at 1_500. A belief she could not write
  # down in one sentence was a belief the file silently refused to keep.
  #
  # NOTE THE UNITS, they are not the same. The per-entry caps below are measured
  # in CHARACTERS (`text.length`), while MAX_FILE_LENGTH is measured in BYTES
  # (`content.bytesize`) because that is what the rotation arithmetic on the file
  # has to use. Portuguese is not ASCII: accented vowels are two bytes each, so
  # 1_500 characters of her prose is nearer 1_800 bytes. Anything reasoning about
  # "how much fits" has to convert, which is why the numbers are called out here
  # rather than left to be compared as if they were the same quantity.
  MAX_NOTE_LENGTH = 1_500
  MAX_SELF_SAVE_LENGTH = 3_000
  # Doubled from 12_000 once the card moved to 64_000 tokens. This file is injected
  # into her system block on EVERY prompt (BentoSystemBlock::SELF_SEPARATOR), so
  # the cap is really a statement about per-request cost, and it now costs about
  # 5_800 tokens at the measured ~3.47 characters per token -- comfortably inside
  # the window, but it is paid on every single request, which is the trade this
  # constant exists to make explicit.
  #
  # Raising the per-entry cap 5x while doubling the file cap is worth noticing:
  # at full length a note now costs five times as much, so a FULL file holds
  # FEWER long beliefs than the old file held short ones. That is the intended
  # trade -- fewer, more complete beliefs beat many truncated ones -- but it does
  # mean the status line's "crenças N" count can drop after this change.
  MAX_FILE_LENGTH = 24_000
  BELIEF_PREFIX = "@belief"
  SELF_SAVE_PREFIX = "@self_save"
  MARKER_PATTERN = /\A(?:@belief|@self_save):/i

  # Two or more *consecutive* Han ideographs. A single isolated ideograph is
  # not drift — Bento legitimately writes 田 口 目 as ASCII-art examples, and one
  # of those lives in bento_messages as a perfectly good reply. Chinese prose
  # (收到, 事实, 发现会) is always a run, so this catches the thing that matters
  # without rejecting the thing that does not.
  #
  # Notes are version-controlled and ship in every backup, so a contaminated
  # belief line would persist forever. Rejecting the write is the only place to
  # stop it: the reply itself still reaches the user untouched.
  FOREIGN_SCRIPT_PATTERN = /\p{Han}{2,}/

  # What a single write truly did. A rejected note carries its reason; a
  # persisted note carries any rotation it forced (truth about the file being
  # reshuffled under the cap, never hidden inside a bare true).
  WriteResult = Struct.new(:kind, :text, :status, :reason, :rotated, keyword_init: true) do
    def persisted?
      status == :persisted
    end

    def rejected?
      status == :rejected
    end

    def message
      return "nota #{kind} gravada" if persisted?

      "nota #{kind} recusada (#{reason})"
    end
  end

  # The truth of a rotation: how many oldest lines left the top layer for the
  # archive, at what byte cost, and whether either side of the move failed.
  # `rolled_back` means the top layer kept its original content and the note
  # was refused rather than written over a broken state.
  Rotation = Struct.new(:moved, :before_bytes, :after_bytes, :archive_written, :rolled_back, keyword_init: true) do
    def applied?
      archive_written && !rolled_back
    end

    def message
      base = "#{moved} linha(s) antiga(s) movida(s) para o arquivo (#{before_bytes} -> #{after_bytes} B)"
      return base if applied?

      archive_written ? "#{base}; topo restaurado, nota recusada" : "#{moved} linha(s) recusada(s) no arquivo; topo intacto, nota recusada"
    end
  end

  # Aggregate truth of a batch, with each rejected note and its own reason.
  Batch = Struct.new(:accepted, :rejected, keyword_init: true) do
    def persisted
      accepted.size
    end

    def dropped
      rejected.size
    end

    def success?
      rejected.empty?
    end

    def rotations
      accepted.filter_map(&:rotated)
    end

    def message
      total = persisted + dropped
      parts = [ "bento_self_notes: #{persisted}/#{total} nota(s) persistida(s)" ]
      parts << "#{dropped} recusada(s): #{rejected.map { |r| "#{r.kind}(#{r.reason})" }.join(", ")}" if dropped.positive?
      parts << "#{rotations.sum(&:moved)} linha(s) antiga(s) movida(s) para o arquivo" if rotations.any?
      parts.join("; ")
    end
  end

  class << self
    # The global layer: beliefs Bento holds about HERSELF, not about a tenant.
    # Tenant-independent by definition, which is what makes it safe for every
    # surface to read.
    def global_path
      BentoRuntimeDir.root.join("bento-self.md")
    end

    # The tenant layer: what happened in one conversation. Never shared.
    def tenant_path(business_id = Current.business_id)
      return nil if business_id.blank?

      BentoRuntimeDir.root.join("self-notes", "#{business_id}.md")
    end

    def path
      return ENV["BENTO_SELF_NOTES_PATH"] if ENV["BENTO_SELF_NOTES_PATH"].present?

      tenant_path || global_path
    end

    # What a session should actually read: her own beliefs, PLUS this tenant's
    # notes. Both layers, in that order, and never another tenant's file.
    #
    # The Traycer plugin (bento.js) already reads the whole self-notes/ glob
    # plus bento-self.md, so before this the two surfaces disagreed: a note she
    # wrote was visible to the agent and structurally unreachable from the app
    # Pedro actually talks to her through. One line of branching, at
    # bento_self_notes.rb, was the whole cause.
    #
    # Read the whole self-notes/ directory instead? NO. That is how one tenant's
    # conversation ends up inside another tenant's head. Global is safe to share
    # because it is global; tenant files are not, and the filter is the point.
    # Bento's global beliefs are HERS. A second profile must not receive them
    # by default, so the global layer is gated on the profile being Bento's --
    # not on the profile declaring itself read-only, which is the second defence,
    # not the first. read_only? now only decides whether the WRITING instruction
    # is offered, which is a different question.
    def read_all
      layers = []
      global = BentoProfile.current.bento? ? read_file(global_path) : nil
      layers << global if global.present?
      tenant = read_file(tenant_path)
      layers << tenant if tenant.present? && tenant != global
      layers.join("\n")
    end

    def read_file(file)
      return "" if file.blank?
      return "" unless File.exist?(file)

      File.read(file, encoding: "UTF-8")
    rescue SystemCallError
      ""
    end

    def archive_path
      "#{path}.archive"
    end

    def read
      read_file(path)
    end

    # Splits @belief / @self_save lines out of a reply. Every marked line is
    # accounted for: real notes come back in :entries; marked lines that carry
    # no text come back in :rejected (with the reason) instead of vanishing.
    # Returns { entries:, kept:, rejected: }.
    def extract(content)
      raw_lines = Array(content.to_s.split("\n"))
      notes, kept = raw_lines.partition { |line| line.strip.match?(MARKER_PATTERN) }
      entries = []
      rejected = []
      notes.each do |line|
        stripped = line.strip
        text = stripped.sub(/\A#{MARKER_PATTERN}\s*/, "")
        pair = { kind: stripped.match?(/\A@self_save:/i) ? :self_save : :belief }
        if text.blank?
          rejected << pair.merge(text: "", reason: :blank)
        else
          entries << pair.merge(text: text)
        end
      end
      { entries: entries, kept: kept.join("\n"), rejected: rejected }
    end

    def append_all(entries)
      accepted = []
      rejected = []
      Array(entries).each do |entry|
        result = entry.is_a?(Hash) ? append_entry(entry[:kind] || :belief, entry[:text]) : append_entry(:belief, entry)
        result.persisted? ? accepted << result : rejected << result
      end
      Batch.new(accepted: accepted, rejected: rejected)
    end

    def append(note)
      note.is_a?(Hash) ? append_entry(note[:kind] || :belief, note[:text]) : append_entry(:belief, note)
    end

    # Health snapshot for the status line: how full the top layer is, and what
    # the archive really holds. Same :count/:bytes contract as always, plus the
    # pressure view Bento needs to know before the cap bites.
    def stats
      content = read
      archive = File.exist?(archive_path) ? File.read(archive_path, encoding: "UTF-8") : ""
      {
        # A silently-missing notes directory used to report count 0 forever,
        # which is indistinguishable from "she has written nothing" and hid a
        # real path mismatch. The truth belongs in the status line Bento reads.
        missing: !File.exist?(path) && content.empty?,
        path: path.to_s,
        count: content.lines.count { |line| line.match?(/\A\s*-\s+/) },
        bytes: content.bytesize,
        cap_bytes: MAX_FILE_LENGTH,
        usage_pct: content.empty? ? 0.0 : ((content.bytesize.to_f / MAX_FILE_LENGTH) * 100).round(1),
        archive_bytes: archive.bytesize,
        archive_lines: archive.lines.count { |line| line.match?(/\A- /) }
      }
    end

    private

    # Beliefs and self-saves are plain prose; anything that looks like a
    # markdown structural line (# headers, = underlines, --- rules) is rejected
    # so the growing top layer can never impersonate the immutable core blocks.
    # The return value is always a WriteResult — the reason is never swallowed.
    def append_entry(kind, note)
      kind = kind.to_sym == :self_save ? :self_save : :belief
      text = note.to_s.strip
      result = WriteResult.new(kind: kind, text: text, status: :rejected)

      if text.blank?
        return result.dup.tap { |r| r.reason = :blank }
      end
      if text.length > (kind == :self_save ? MAX_SELF_SAVE_LENGTH : MAX_NOTE_LENGTH)
        return result.dup.tap { |r| r.reason = :oversize }
      end
      if text.match?(/\A(?:#|=|---)/)
        return result.dup.tap { |r| r.reason = :structural }
      end
      if text.match?(FOREIGN_SCRIPT_PATTERN)
        return result.dup.tap { |r| r.reason = :foreign_script }
      end

      current = read
      if current.split("\n").any? { |line| stable_text(line) == text.downcase }
        return result.dup.tap { |r| r.reason = :duplicate }
      end

      rendered = rendered_line(kind, text)
      rotation = make_room_for(current, rendered)
      if rotation && !rotation.applied?
        return WriteResult.new(kind: kind, text: text, status: :rejected, reason: :rotation_failed, rotated: rotation)
      end

      begin
        FileUtils.mkdir_p(File.dirname(path))
        atomic_append(path, rendered)
      rescue SystemCallError
        return WriteResult.new(kind: kind, text: text, status: :rejected, reason: :unwritable, rotated: rotation)
      end

      WriteResult.new(kind: kind, text: text, status: :persisted, rotated: rotation)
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
    # layer grows by observation, never by redaction. Returns nil when no room
    # is needed, else a Rotation that tells the truth about every side of the
    # move. All writes are atomic (temp file + rename), so a failure never
    # leaves the file truncated or duplicated.
    def make_room_for(notes, rendered)
      incoming = rendered.bytesize + 1
      return nil if notes.bytesize + incoming <= MAX_FILE_LENGTH

      lines = notes.split("\n")
      kept = []
      size = 0
      lines.reverse_each do |line|
        bytes = line.bytesize + 1
        break if size + bytes + incoming > MAX_FILE_LENGTH

        kept.unshift(line)
        size += bytes
      end
      moved = lines[0, lines.size - kept.size]
      before = notes.bytesize
      return nil if moved.empty?

      archive_added = [ "", "## arquivo #{Date.today.strftime("%d/%m/%Y")}", *moved ].join("\n")
      begin
        FileUtils.mkdir_p(File.dirname(archive_path))
        atomic_append(archive_path, archive_added)
      rescue SystemCallError
        return Rotation.new(moved: moved.size, before_bytes: before, after_bytes: before, archive_written: false, rolled_back: true)
      end

      top_bytes = kept.empty? ? 0 : kept.sum { |line| line.bytesize + 1 }
      after = top_bytes + incoming
      begin
        atomic_write(path, kept.empty? ? "" : "#{kept.join("\n")}\n")
      rescue SystemCallError
        return Rotation.new(moved: moved.size, before_bytes: before, after_bytes: after, archive_written: true, rolled_back: true)
      end
      Rotation.new(moved: moved.size, before_bytes: before, after_bytes: after, archive_written: true, rolled_back: false)
    end

    # Writes by temp file + rename so the destination is never observed
    # truncated or half-written.
    def atomic_write(path, content)
      tmp = "#{path}.tmp#{Process.pid}"
      File.open(tmp, "w", encoding: "UTF-8") { |file| file.write(content) }
      File.rename(tmp, path)
    ensure
      File.delete(tmp) if File.exist?(tmp)
    end

    def atomic_append(path, content)
      existing = File.exist?(path) ? File.read(path, encoding: "UTF-8") : ""
      body = existing.empty? ? content : "#{existing.rstrip}\n#{content}"
      body += "\n" unless body.end_with?("\n")
      atomic_write(path, body)
    end
  end
end
