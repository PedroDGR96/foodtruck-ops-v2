require "json"
require "pathname"

class BentoMemoryExporter
  Cursor = Data.define(:created_at, :sequence)

  CJK_RUN_PATTERN = /\p{Han}{2,}/
  CJK_RUN_NOTICE = "[nota: segmento CJK nesta mensagem — drift de idioma, nao traduzido]"

  def self.call(business, dir)
    new(business, dir).call
  end

  def initialize(business, dir)
    @business = business
    @dir = Pathname.new(dir)
  end

  def call
    result = { exported: 0, files: 0 }
    return result unless @dir.directory?

    Tenancy.with_business(@business) do
      BentoSyncState.transaction do
        state = BentoSyncState.lock.find_or_initialize_by(key: watermark_key)
        cursor = decode_cursor(state.value)
        messages = BentoMessage.where(role: %w[user assistant])
                               .where(cursor_scope(cursor))
                               .order(:created_at, :sync_sequence)
                               .to_a
        append(messages, result)
        state.update!(value: encode_cursor(messages.last)) if messages.any?
      end
    end
    result
  end

  private

  def cursor_scope(cursor)
    if cursor.sequence
      [ "(created_at > ?) OR (created_at = ? AND sync_sequence > ?)", cursor.created_at, cursor.created_at, cursor.sequence ]
    else
      [ "created_at > ?", cursor.created_at ]
    end
  end

  def encode_cursor(message)
    JSON.generate(
      version: 2,
      created_at: message.created_at.utc.iso8601(6),
      sync_sequence: message.sync_sequence
    )
  end

  def decode_cursor(value)
    return Cursor.new(Time.at(0).utc, nil) if value.blank? || value == "0"

    data = JSON.parse(value)
    Cursor.new(Time.iso8601(data.fetch("created_at")), data.fetch("sync_sequence"))
  rescue JSON::ParserError, KeyError, ArgumentError
    Cursor.new(Time.at(0).utc, nil)
  end

  def append(messages, result)
    messages.group_by { |message| message.created_at.to_date }.each do |date, rows|
      path = @dir.join("#{date.iso8601}.md")
      rows.each { |message| append_message(path, message) }
      result[:files] += 1
      result[:exported] += rows.length
    end
  end

  def append_message(path, message)
    line = export_line(message)
    signature = export_signature(message)
    path.open("a+") do |file|
      file.flock(File::LOCK_EX)
      file.rewind
      content = file.read
      if content.include?(signature)
        unless content.end_with?("\n")
          file.seek(0, IO::SEEK_END)
          file.write("\n")
          file.flush
          file.fsync
        end
        next
      end

      file.seek(0, IO::SEEK_END)
      file.truncate(complete_prefix_length(content))
      file.seek(0, IO::SEEK_END)
      file.write(line)
      file.flush
      file.fsync
    end
  end

  def complete_prefix_length(content)
    return content.bytesize if content.empty? || content.end_with?("\n")

    newline = content.rindex("\n")
    newline ? newline + 1 : 0
  end

  # A belief is a curated claim about herself, so BentoSelfNotes refuses a CJK
  # run outright. This file is the opposite case and needs the opposite
  # treatment: it is an append-only verbatim record whose per-message signature
  # has to keep matching across resumes. Dropping a message here would be
  # silent data loss in the one place we still have her original words, so the
  # line is written exactly as it happened and *labelled* instead — the same
  # contract as the compactor's truncation notice. Someone reading the export
  # later can then tell a drifted reply from an ordinary one instead of
  # trusting that silence means it never happened.
  def export_line(message)
    label = message.role == "user" ? "EU (web)" : "Bento"
    content = message.content.to_s.gsub(/\s+/, " ").strip
    notice = content.match?(CJK_RUN_PATTERN) ? " #{CJK_RUN_NOTICE}" : ""
    "- #{message.created_at.strftime('%H:%M')} [sync] #{label}: #{content}#{notice} #{export_signature(message)}\n"
  end

  def export_signature(message)
    "<!-- bento-export:#{message.id} -->"
  end

  def watermark_key
    "export_id:#{@business.id}"
  end
end
