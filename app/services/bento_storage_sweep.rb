# Reclaims test-environment ActiveStorage bytes and rows that transactional
# fixtures leak in BOTH directions.
#
# `use_transactional_fixtures = true` rolls back DB rows but not the files on
# disk, so every suite run leaves bytes behind. Meanwhile `BentoFile`'s durable
# blob insert deliberately goes through a separate PG connection so the row
# survives the tenant transaction's rollback, so in test that same trick leaks
# rows whose bytes were never persisted.
#
# Neither leak is reachable from `BentoOrphanBlobPurgeJob`: that job can only see
# rows, so it can never touch a file whose row was rolled back, and it never
# removes a row whose bytes are already gone.
#
# The two directions carry very different risk, so they are bounded differently.
#
#   * A file with no blob row cannot be referenced by anything, so deleting it is
#     unambiguous. Unbounded, because reclaiming ~13k files is the whole point.
#   * A row with no file is a weaker signal: it is what you see when the storage
#     root and the database are not actually looking at each other. Bounded by
#     MAX_ROW_PURGES for the same reason BentoOrphanBlobPurgeJob bounds itself --
#     the bound is a safety property, not a tuning knob. If a sweep reports a big
#     `row_orphans_remaining`, that is a signal to investigate the pairing rather
#     than a queue of work.
#
# Both directions are resumable: a partial run simply leaves the remainder.
#
# Test-only by construction. See #assert_test_environment!.
class BentoStorageSweep
  MAX_ROW_PURGES = 500

  class RefusedError < StandardError; end

  Result = Struct.new(:byte_orphans, :row_orphans, :row_orphans_remaining,
                      :bytes_freed, :applied, keyword_init: true) do
    def summary
      verb = applied ? "deleted" : "reclaimable"
      parts = [ "#{byte_orphans} orphaned file(s) (#{bytes_freed} bytes) #{verb}",
                "#{row_orphans} dangling row(s) #{verb}" ]
      parts << "#{row_orphans_remaining} still beyond MAX_ROW_PURGES" if row_orphans_remaining.positive?
      "#{applied ? 'applied' : 'dry run'}: #{parts.join(', ')}"
    end
  end

  def self.call(dry_run: true)
    new(dry_run: dry_run).call
  end

  def initialize(dry_run: true)
    @dry_run = dry_run
  end

  def call
    assert_test_environment!

    db_keys = ActiveStorage::Blob.distinct.pluck(:key)
    on_disk = stored_files

    byte_orphans = on_disk.reject { |path| db_keys.include?(File.basename(path)) }
    row_orphans = db_keys - on_disk.map { |path| File.basename(path) }
    freed = byte_orphans.sum { |path| size_of(path) }

    doomed_rows = row_orphans.first(MAX_ROW_PURGES)
    held_back = row_orphans.size - doomed_rows.size

    unless @dry_run
      byte_orphans.each { |path| File.delete(path) }
      ActiveStorage::Blob.where(key: doomed_rows).delete_all if doomed_rows.any?
    end

    Result.new(byte_orphans: byte_orphans.size, row_orphans: doomed_rows.size,
               row_orphans_remaining: held_back, bytes_freed: freed, applied: !@dry_run)
  end

  private

  def assert_test_environment!
    # This sweep exists because the test suite leaks. Pointed at a real storage
    # root it would be deleting user data on the strength of a guess about what
    # "unreferenced" means, so it refuses to run anywhere else at all.
    raise RefusedError, "refusing to sweep in #{Rails.env}: test environment only" unless Rails.env.test?

    return if ActiveStorage::Blob.service.respond_to?(:root)

    raise RefusedError, "ActiveStorage::Blob.service is not a Disk service; nothing to sweep"
  end

  def stored_files
    Dir.glob(service_root.join("**", "*").to_s).select do |path|
      # Never follow a symlink out of the root, and never touch dotfiles --
      # `.keep` is referenced by .gitignore/.dockerignore and must survive.
      File.file?(path) && !File.symlink?(path) && !File.basename(path).start_with?(".")
    end
  end

  def service_root
    Pathname.new(ActiveStorage::Blob.service.root)
  end

  def size_of(path)
    File.size(path)
  rescue Errno::ENOENT
    0
  end
end
