# API tokens are bearer credentials: a SHA-256 digest is stored, the raw value
# is shown once at issue time. Tokens are intentionally NOT row-level-secured:
# authentication runs before any tenant context exists, so the lookup must be
# able to see across businesses. The business is still recorded for attribution.
class Token < ApplicationRecord
  # `admin` was here and was removed deliberately.
  #
  # It validated and then granted exactly what `writer` grants, which is the
  # worst state a scope can be in: it looks like a control and is not one. Anyone
  # could request `scope: "admin"` and hold a token indistinguishable from
  # writer.
  #
  # Gating token management on it would not have helped either way:
  #
  #   * Gating only *self-scoped* management crosses no boundary -- you can
  #     already list, mint and revoke your own tokens, so "admin" would be
  #     ceremony rather than a privilege boundary.
  #   * Requiring an existing admin to mint one makes the first admin
  #     console-only, which breaks `bento revoke`, since `bin/bento` mints a
  #     writer token at login and has no way to obtain a stronger one.
  #   * Requiring only writer to mint one makes admin self-service, so every
  #     session holder self-elevates and the tier gates nothing.
  #
  # A genuine privileged tier means *cross-user* token management, which is a
  # real boundary and worth building -- but not before `tokens` carries a row
  # level security policy. It has a `business_id` column that nothing enforces,
  # so a privilege tier on it today would rest on a column rather than on the
  # database.
  SCOPES = %w[reader writer].freeze

  # Ordered, so a scope can be checked as a floor rather than by string compare:
  # reader < writer. An unrecognised scope ranks -1 and is therefore refused,
  # never defaulted to permissive.
  SCOPE_RANK = SCOPES.each_with_index.to_h.freeze

  # A bearer token with no expiry is a permanent credential: anyone who copies it
  # out of ~/.config/bento/token holds it until someone remembers to revoke it.
  # issue! therefore stamps a default expiry; passing expires_in: nil is the only
  # way to mint a non-expiring token, and it has to be asked for deliberately.
  DEFAULT_TTL = 90.days

  belongs_to :business
  belongs_to :user

  validates :scope, inclusion: { in: SCOPES }
  validates :name, presence: true

  before_validation :set_business_from_user
  before_validation :ensure_token_digest

  scope :active, -> { where(active: true) }
  scope :expired, -> { where.not(expires_at: nil).where(arel_table[:expires_at].lteq(Time.current)) }

  def self.digest(raw)
    Digest::SHA256.hexdigest(raw.to_s)
  end

  def self.authenticate(raw)
    return nil if raw.blank?

    find_by(token_digest: digest(raw))
  end

  # True when `actual` carries at least the power of `required`.
  def self.sufficient?(actual, required)
    (SCOPE_RANK[actual.to_s] || -1) >= (SCOPE_RANK[required.to_s] || 0)
  end

  def self.issue!(user:, scope:, name:, expires_in: DEFAULT_TTL)
    raw = SecureRandom.hex(32)
    token = new(user: user, scope: scope, name: name, token_digest: digest(raw))
    token.expires_at = expires_in&.from_now
    token.save!
    [ token, raw ]
  end

  def expired?
    expires_at.present? && expires_at <= Time.current
  end

  def touch_last_used!
    update_column(:last_used_at, Time.current)
  end

  private

  def set_business_from_user
    self.business_id ||= user&.business_id
  end

  def ensure_token_digest
    self.token_digest ||= self.class.digest(SecureRandom.hex(32))
  end
end
