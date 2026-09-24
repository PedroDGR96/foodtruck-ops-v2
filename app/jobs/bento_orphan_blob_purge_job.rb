# Sweeps orphaned ActiveStorage blobs: files whose blob row has no attachment
# (e.g. an interrupted share) and that have been sitting around for at least
# `hours`. active_storage tables are global (no RLS), so this runs without
# tenancy. Attached blobs are never touched.
class BentoOrphanBlobPurgeJob < ApplicationJob
  MAX_PURGES = 500

  def perform(hours: 24)
    candidate_ids(hours).each { |id| purge_candidate(id, hours) }
  end

  private

  def candidate_ids(hours)
    ActiveStorage::Blob.unattached
                       .where(created_at: ..hours.hours.ago)
                       .order(:created_at)
                       .limit(MAX_PURGES)
                       .pluck(:id)
  end

  def purge_candidate(id, hours)
    ActiveStorage::Blob.transaction do
      blob = ActiveStorage::Blob.lock.find_by(id: id)
      next unless blob
      next unless blob.created_at <= hours.hours.ago
      next if blob.attachments.exists?

      blob.purge
    end
  end
end
