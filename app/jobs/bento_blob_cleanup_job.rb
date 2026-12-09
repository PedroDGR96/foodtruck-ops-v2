class BentoBlobCleanupJob < ApplicationJob
  def perform(key)
    ActiveStorage::Blob.service.delete(key)
    ActiveStorage::Blob.where(key: key).delete_all
  end
end
