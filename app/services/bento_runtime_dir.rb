# Runtime-written Bento data (memory-mode toggle, per-business self-notes).
# Default location is config/bento under the repo volume mount (compose mounts
# `.:/rails`), so these files survive image rebuilds/container recreation as
# long as the host tree is preserved. Override BENTO_RUNTIME_DIR to move them
# off-repo (e.g. a named volume) for container-only deployments.
module BentoRuntimeDir
  def self.root
    Pathname.new(ENV.fetch("BENTO_RUNTIME_DIR", Rails.root.join("config/bento")))
  end
end
