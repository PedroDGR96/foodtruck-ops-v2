require "digest"
require "pathname"

class BentoMemoryImporter
  def self.call(business, dir)
    new(business, dir).call
  end

  def initialize(business, dir)
    @business = business
    @dir = Pathname.new(dir)
  end

  def call
    result = { imported: 0, skipped: 0, files: 0 }
    return result unless @dir.directory?

    now = Time.current
    files = @dir.glob("*.md").sort.map { |path| [ path, signature(path), entries(path, now) ] }
    Tenancy.with_business(@business) do
      BentoMessage.transaction(requires_new: true) do
        files.each do |path, file_signature, parsed_entries|
          key = signature_key(path)
          next if BentoSyncState.fetch(key) == file_signature

          parsed_entries.each do |entry|
            if duplicate?(entry)
              result[:skipped] += 1
            else
              BentoMessage.create!(
                business: @business,
                role: entry[:role],
                content: entry[:content],
                created_at: entry[:created_at]
              )
              result[:imported] += 1
            end
          end
          BentoSyncState.advance(key, file_signature)
          result[:files] += 1
        end
      end
    end
    result
  end

  private

  def signature(path)
    Digest::SHA256.file(path).hexdigest
  end

  def entries(path, now)
    date = date_from_path(path)
    path.readlines.filter_map do |line|
      time = line[/\A- (\d{2}:\d{2})/, 1]
      entry = BentoDiaryLine.parse(line)
      next unless time && entry && %w[user assistant].include?(entry.role)

      {
        role: entry.role,
        content: entry.content,
        # A diary file is named after its day (2026-09-27.md); stamping a
        # late-night line with today's date at an early-morning import would
        # push created_at into the future, drown the newest-60 window, and
        # hide every real message from the console. Use the file's own date
        # and never let the result drift past now. `now` is frozen once per
        # import so same-instant clamps stay comparable for deduplication.
        created_at: [ Time.zone.parse("#{date} #{time}"), now ].min
      }
    end
  end

  def date_from_path(path)
    path.basename.to_s[/\A(\d{4}-\d{2}-\d{2})\.md\z/, 1].presence || Date.current.to_s
  end

  def duplicate?(entry)
    window = entry[:created_at]..entry[:created_at].change(sec: 59)
    BentoMessage.exists?(role: entry[:role], content: entry[:content], created_at: window)
  end

  def signature_key(path)
    "import_sig:#{@business.id}:#{path.basename}"
  end
end
