class BentoSyncState < ApplicationRecord
  validates :key, :value, presence: true

  def self.fetch(key)
    find_by(key: key)&.value
  end

  def self.advance(key, value)
    transaction do
      state = lock.find_or_initialize_by(key: key)
      state.update!(value: value.to_s)
      state
    end
  end
end
