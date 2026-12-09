# frozen_string_literal: true

# Closes ledger entries once his reply has actually landed.
#
# The ordering is the whole design: an entry stays UNCHECKED until he answers,
# and only then is `actual` written. That gap is what makes the entry
# falsifiable — she committed to a prediction while it was still a prediction,
# and the record can contradict her afterwards.
#
# Called from the request path in BentoChatController, right after his message is
# persisted and BEFORE the system block is built -- see the note at the call site.
# Inside the tenant block, so RLS applies.
class BentoConsequenceLedgerResolver
  # Generous on purpose. An earlier 12-char cap truncated almost every real
  # reply -- "isso destruiu-me" is 14 -- which meant the ledger was graded
  # against a fragment instead of the evidence. 280 keeps whole replies and only
  # clips the pathological ones.
  MAX_REPLY_CHARS = 280

  def self.call(...) = new(...).call

  def initialize(business_id:, user_message:)
    @business_id = business_id
    @user_message = user_message
  end

  def call
    Tenancy.with_business(@business_id) { resolve }
  end

  private

  attr_reader :business_id, :user_message

  def resolve
    # Only the most recent pending entry closes against this reply. If she
    # stacked two commitments, the newest is the one his answer is about.
    entry = BentoConsequenceLedger.pending.recent.first
    return false if entry.nil?

    # user_message_id records WHICH reply settled it. Without it the outcome text
    # is stored but nothing links the verdict back to the message it came from,
    # so a contested entry cannot be checked against the actual conversation --
    # and the column in the migration would be dead schema.
    entry.update!(
      actual: reply_excerpt,
      checked_at: Time.current,
      user_message_id: user_message.id
    )
    true
  end

  def reply_excerpt
    text = user_message.content.to_s.strip
    return text if text.length <= MAX_REPLY_CHARS

    "#{text[0, MAX_REPLY_CHARS]}…"
  end
end
