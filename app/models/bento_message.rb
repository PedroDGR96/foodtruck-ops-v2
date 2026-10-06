class BentoMessage < ApplicationRecord
  include BusinessScoped

  ROLES = %w[user assistant system].freeze

  # Asynchronous-generation lifecycle, tracked on the user row that owns the
  # prompt. Assistant replies leave these blank.
  GENERATION_QUEUED = "queued"
  GENERATION_RUNNING = "running"
  GENERATION_SUCCEEDED = "succeeded"
  GENERATION_FAILED = "failed"

  GENERATION_STATUSES = [ GENERATION_QUEUED, GENERATION_RUNNING, GENERATION_SUCCEEDED, GENERATION_FAILED ].freeze

  belongs_to :user, optional: true

  # An assistant reply records the user message that produced it. The partial
  # unique index on original_message_id makes persistence idempotent across
  # job retries.
  belongs_to :original_message, class_name: "BentoMessage", optional: true, inverse_of: false

  validates :role, inclusion: { in: ROLES }
  validates :content, presence: true
  validates :generation_status, inclusion: { in: GENERATION_STATUSES }, allow_nil: true

  scope :recent, ->(days: 30) { where(created_at: days.days.ago..) }
end
