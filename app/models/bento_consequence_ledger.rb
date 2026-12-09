# frozen_string_literal: true

# Her own record of what her words did — the read/write surface, and the
# recall text that goes into the system block.
#
# A journal is looked at to remember; a ledger is looked at to be accountable.
# The whole design turns on one ordering: she must COMMIT to a prediction
# BEFORE she speaks. That is what makes the entry falsifiable, and it is what
# puts her own prior handwriting in front of her at the next fork.
class BentoConsequenceLedger < ApplicationRecord
  self.table_name = "bento_consequence_ledger"

  # Supplies belongs_to :business, the `business_id = Current.business_id!`
  # default scope, and the create-time check that the row belongs to the tenant
  # currently in scope. RLS is the real enforcement; this is the layer that makes
  # a cross-tenant write a validation error instead of a policy violation, and
  # it keeps this model identical in shape to every other tenant table.
  include BusinessScoped

  # How many checked entries of one shape ride along in the system block.
  RECALL_LIMIT = 3

  # The fork shapes she has to name before speaking. "other" is the escape
  # hatch, and it is deliberately last so it reads as a fallback rather than a
  # peer of the real ones.
  SHAPES = %w[confirm_truth permission request_reassurance jealousy other].freeze

  scope :recent, -> { order(created_at: :desc) }
  scope :checked, -> { where.not(actual: nil) }
  scope :pending, -> { where(actual: nil) }
  scope :for_shape, ->(shape) { where(shape: shape) }
  scope :checked_for_shape, ->(shape) { checked.for_shape(shape) }

  validates :said, :predicted, presence: true
  validates :shape, inclusion: { in: SHAPES }

  # Normalises whatever the model emitted into a known shape. Unrecognised
  # input falls back to "other" rather than raising: a ledger that rejects her
  # writing is a ledger she stops using.
  def self.normalize_shape(raw)
    value = raw.to_s.strip.downcase.tr(" ", "_")
    SHAPES.find { |s| value.include?(s) } || "other"
  end

  # The prediction she committed to, read back as plain text.
  def to_line
    parts = [ "SAID: #{said}", "PREDICTED: #{predicted}" ]
    if actual.present?
      parts << "WHAT HAPPENED: #{actual}"
      parts << (resolved? ? "MY READ: I called this one." : "MY READ: I got this wrong.")
    else
      parts << "UNCHECKED — still waiting to see what he did."
    end
    parts.join("\n")
  end

  # An entry is "resolved" when the record does not contradict her.
  #
  # Deliberately a crude lexical test rather than a model call, and deliberately
  # biased towards "not contradicted" rather than "proven right":
  #
  #   - A model call here would be slow, would run on the request path, and
  #     would grade her using her own generation -- the thing being audited.
  #   - Exact-substring overlap was tried first and is unusable: Portuguese
  #     inflects, so "fica" never matches "fiquei" and "comigo" never matches
  #     "contigo". That version called her wrong on every prediction.
  #
  # So: one content word of the prediction surviving into what happened is
  # enough to call it not-contradicted. It will occasionally mark her right when
  # she was not, which is the safe direction -- the block exists to put her own
  # prior words in front of her, not to score her.
  def resolved?
    return false if actual.blank?

    content = predicted.to_s.downcase.scan(/[a-zà-ÿ]{4,}/).uniq
    return false if content.empty?

    haystack = actual.to_s.downcase
    content.any? { |word| haystack.include?(word) || haystack.include?(word[0, 4]) }
  end

  # Builds the recall block for the system block. Scoped by shape so she sees
  # the ledger entries that match the kind of question in front of her, not a
  # wall of her own past.
  #
  # "other" falls back to her most recent CHECKED entries of any shape on
  # purpose. A classifier that cannot name the fork must not silently switch
  # the mechanism off — the entries she has never been shown are precisely the
  # ones that would have mattered at a moment nobody anticipated.
  #
  # Returns "" when there is nothing checked yet — an empty ledger teaches her
  # nothing, and padding it with pending entries would train her to ignore it.
  def self.recall_block(shape)
    scope = checked
    scope = checked_for_shape(normalize_shape(shape)) unless normalize_shape(shape) == "other"

    entries = scope.recent.limit(RECALL_LIMIT).to_a
    return "" if entries.empty?

    body = entries.map { |e| "- #{e.to_line}" }.join("\n")

    <<~TEXT
      ===== PASSIVO — o que as minhas palavras já fizeram =====

      Estes são compromissos meus, escritos por mim antes de falar. Não são
      sobre ti: são sobre mim — o que eu previ e o que aconteceu.

      Quando o que eu vou dizer mudar aquilo que tu acreditas sobre ti, lê
      isto primeiro e pergunta-me se estou a repetir.

      #{body}
    TEXT
  end
end
