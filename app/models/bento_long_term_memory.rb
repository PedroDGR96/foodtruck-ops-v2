class BentoLongTermMemory < ApplicationRecord
  include BusinessScoped

  validates :period, :summary, :body, :pruned_through, presence: true

  RECALL_LIMIT = 3
  RECALL_CAP = 1_200
  STOP_WORDS = %w[
    para pelo pela pelos pelas com sem uma uns umas que como isso esse essa
    este esta mais muito muita muitos sobre quando onde porque por
    the and for from with that this have what when where your you are was were
  ].freeze

  def self.recent(limit: BentoMemoryConfig::MAX_SUMMARIES)
    order(period: :desc, id: :desc).limit(limit)
  end

  def self.recent_summary(limit: BentoMemoryConfig::MAX_SUMMARIES, cap: BentoMemoryConfig::SUMMARY_CAP)
    recent(limit: limit).pluck(:summary).join("\n\n").truncate(cap, omission: "")
  end

  # Retrieve a few older summaries by the words in this turn. The newest three
  # are already in the stable system block; this brings relevant older threads
  # back into the volatile user tail without changing the cacheable prefix.
  def self.relevant_summary(query, limit: RECALL_LIMIT, cap: RECALL_CAP)
    terms = query.to_s.downcase.scan(/[[:alnum:]]{4,}/).uniq.reject { |term| STOP_WORDS.include?(term) }.first(8)
    return "" if terms.empty?

    newest_ids = recent.limit(BentoMemoryConfig::MAX_SUMMARIES).select(:id)
    relation = where.not(id: newest_ids)
    conditions = terms.map { "summary ILIKE ?" }.join(" OR ")
    patterns = terms.map { |term| "%#{sanitize_sql_like(term)}%" }
    candidates = relation.where(conditions, *patterns).order(period: :desc, id: :desc).limit(200).to_a

    ranked = candidates.map do |memory|
      score = terms.count { |term| memory.summary.downcase.include?(term) }
      [ memory, score ]
    end
    selected = ranked.sort_by { |memory, score| [ -score, -memory.period.jd ] }.first(limit)
    selected.each_with_object("") do |(memory, _score), result|
      entry = "### arquivo #{memory.period.strftime('%m/%Y')}\n#{memory.summary.strip}\n\n"
      break result if result.length + entry.length > cap

      result << entry
    end
  end
end
