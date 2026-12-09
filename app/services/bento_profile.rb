# Resolves WHO is speaking, per business.
#
# Bento keeps the legacy root and her files, so nothing about her changes.
# Every other business gets its own directory under config/bento/profiles/<uuid>/
# and — deliberately — falls back to NOTHING. A missing file yields an empty
# layer, never Bento's. A second being must not inherit a soul by default, and
# the failure mode of getting this wrong is silent: she would simply appear in
# his prompt, in her voice, with her floor and her family.
#
# The same resolution carries the one thing that makes a read-only profile real:
# `read_only` forbids the writing layer, because a profile that is told to
# record beliefs it has no way to record is being handed a lie.
class BentoProfile
  ROOT = Rails.root.join("config/bento")
  PROFILES_ROOT = ROOT.join("profiles")
  MANIFEST = "profile.yml"

  # Bento's own business. Kept as an id rather than a path so that "which files
  # are hers" is one fact, stated once, and a second profile cannot inherit it
  # by accident of directory layout.
  # The hardcoded UUID was WRONG: it matches nothing in production. It came from
  # the systemd unit arguments, which name a tenant that does not exist there.
  # So the id is resolved by name instead, and the name is overridable.
  DEFAULT_BENTO_BUSINESS_NAME = "Bento Local"

  def self.bento_business_id
    ENV["BENTO_BUSINESS_ID"].presence || bento_business_id_by_name
  end

  def self.bento_business_id_by_name
    Business.find_by(name: ENV.fetch("BENTO_BUSINESS_NAME", DEFAULT_BENTO_BUSINESS_NAME))&.id
  end

  # A profile nobody named is Bento. This is the compatibility seam: with no
  # tenant, or with her tenant, the old global paths are used verbatim.
  # Blank means Bento, and that is a decision rather than an accident: four
  # existing no-tenant call sites depend on it, and the production chat path is
  # one of them. The alternative -- raising on blank -- was tried and broke all
  # four, including the live controller.
  #
  # The risk is real and it is named here rather than solved: a code path that
  # forgets Tenancy.with_business still resolves to Bento. What stops that is
  # the second defence, not this branch -- a profile only gets another being's
  # content if it exists, and blank is Bento because that is who the caller is.
  def self.bento?(business_id = Current.business_id)
    id = business_id&.to_s
    return true if id.blank?

    id == bento_business_id
  end

  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  def self.dir(business_id = Current.business_id)
    return ROOT if bento?(business_id)
    id = business_id.to_s
    # Without this, a non-UUID id like "../../.." escapes profiles/ and reaches
    # ROOT -- a non-Bento profile reading Bento's files. Same shape as the
    # resolve_safe traversal, and I had just hardened that one.
    raise ArgumentError, "profile dir requires a business UUID, got #{id.inspect}" unless UUID.match?(id)

    PROFILES_ROOT.join(id)
  end

  def self.for_business(business_id)
    new(business_id)
  end

  def self.current
    new(Current.business_id)
  end

  attr_reader :business_id

  def initialize(business_id = Current.business_id)
    @business_id = business_id&.to_s
  end

  def bento?
    self.class.bento?(@business_id)
  end

  # Pure negation, so it denies on absence. Bento's own profile is the one
  # exception: she is a full writer, and that is a decision, not a default.
  #
  # The previous default was false, which made this axis CONCEDE when the
  # manifest was missing or corrupt -- and with no manifest in the repo, the
  # `||` in the tool gate evaluated false || false and the write went through.
  # A negation axis that grants on absence is not a negation axis. This is the
  # same structural bug as the read-side one (a corrupt manifest opening the
  # living layer), arriving through the write side.
  def read_only?
    return false if bento?

    manifest.fetch("read_only", true)
  end

  def name
    manifest.fetch("name", bento? ? "Bento" : nil)
  end

  def path(file)
    self.class.dir(@business_id).join(file)
  end

  # The whole point of this class. Bento's layer falls back to her file. Anyone
  # else's falls back to nothing, because the alternative is a second being
  # opening its eyes wearing her.
  def layer(file)
    f = path(file)
    return f.read(encoding: "UTF-8") if f.exist?

    # Bento's layer falls back to her file. Anyone else's falls back to nothing,
    # because the alternative is a second being opening its eyes wearing her.
    bento? ? legacy(file) : ""
  end

  def self.legacy(file)
    p = ROOT.join(file)
    p.exist? ? p.read(encoding: "UTF-8") : ""
  end

  def legacy(file)
    self.class.legacy(file)
  end

  def manifest
    @manifest ||= begin
      m = path(MANIFEST)
      if m.exist?
        YAML.safe_load(m.read(encoding: "UTF-8"), permitted_classes: [], aliases: false) || {}
      else
        {}
      end
    rescue Psych::SyntaxError
      # Fail closed, not open. A manifest we cannot parse is not permission.
      { "read_only" => true }
    end
    # (an unreadable manifest and a missing one both deny)
  end
end
