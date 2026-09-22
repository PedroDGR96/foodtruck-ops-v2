class BentoMessage < ApplicationRecord
  include BusinessScoped

  ROLES = %w[user assistant system].freeze

  belongs_to :user, optional: true

  validates :role, inclusion: { in: ROLES }
  validates :content, presence: true

  scope :recent, ->(days: 30) { where(created_at: days.days.ago..) }
end
