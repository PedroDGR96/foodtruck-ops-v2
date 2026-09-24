require "pathname"

# Idempotent one-off import of the diary markdown files (runtime/memory/*.md)
# into bento_messages as assistant rows. Assistant role (not system) is what
# makes them enter BentoRecall's digest — system rows are injected prompt blocks
# and are skipped there. Content-equality is the idempotency marker: re-running
# imports nothing twice. Self-contained tenancy, so it can be called from a rake
# task or a console without pre-wrapping with_business.
class DiaryImport
  ROW_ROLE = "assistant"

  def self.call(business, dir)
    new(business, dir).call
  end

  def initialize(business, dir)
    @business = business
    @dir = Pathname.new(dir)
  end

  def call
    return { imported: 0, skipped: 0 } unless @dir.directory?

    Tenancy.with_business(@business) do
      BentoMessage.transaction do
        @dir.glob("*.md").sort_by { |path| path.basename.to_s }.each_with_object({ imported: 0, skipped: 0 }) do |path, totals|
          contents = sanitize(path.read)
          next if contents.blank?

          if BentoMessage.exists?(business: @business, role: ROW_ROLE, content: contents)
            totals[:skipped] += 1
          else
            BentoMessage.create!(business: @business, role: ROW_ROLE, content: contents)
            totals[:imported] += 1
          end
        end
      end
    end
  end

  private

  def sanitize(contents)
    contents.valid_encoding? ? contents : contents.scrub
  end
end
