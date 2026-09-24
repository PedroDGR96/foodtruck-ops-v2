class BentoIdentitySyncJob < ApplicationJob
  def perform(source_dir:, runtime_dir:)
    BentoIdentitySync.call(source_dir: source_dir, runtime_dir: runtime_dir)
  end
end
