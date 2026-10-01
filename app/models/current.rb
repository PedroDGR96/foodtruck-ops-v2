class Current < ActiveSupport::CurrentAttributes
  attribute :business
  attribute :chat_mode
  # Which fork shape the question in front of her looks like. Set by the
  # controller from the outgoing user message, read by the ledger recall so it
  # can surface her own prior predictions of the same shape. Defaults to
  # "other" — an unknown shape must still be able to read the ledger rather
  # than silently lose it.
  attribute :ledger_shape, default: "other"

  def business_id
    business&.id
  end

  def business_id!
    business_id || raise(Tenancy::TenantNotSetError, "No current business has been set")
  end
end
