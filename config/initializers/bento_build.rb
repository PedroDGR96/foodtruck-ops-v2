# Frozen at boot so the console status line never pays for a git call per
# request. REVISION (CI/deploy convention) wins, then a short git SHA when the
# repo is mounted (the compose stack bind-mounts ./, .git included), then a
# plain fallback. The git call cannot raise: a missing binary or .git just
# yields an empty string thanks to 2>/dev/null.
module BentoBuild
  SHA = ENV["REVISION"].to_s.presence ||
        `git -C #{Rails.root} rev-parse --short HEAD 2>/dev/null`.strip.presence ||
        "dev"
  STARTED_AT = Time.current.freeze
end
