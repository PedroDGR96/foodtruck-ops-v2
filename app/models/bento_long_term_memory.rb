class BentoLongTermMemory < ApplicationRecord
  include BusinessScoped

  validates :period, :summary, :body, :pruned_through, presence: true

  def self.recent(limit: BentoMemoryConfig::MAX_SUMMARIES)
    order(period: :desc, id: :desc).limit(limit)
  end

  def self.recent_summary(limit: BentoMemoryConfig::MAX_SUMMARIES, cap: BentoMemoryConfig::SUMMARY_CAP)
    recent(limit: limit).pluck(:summary).join("\n\n").truncate(cap, omission: "")
  end
end
