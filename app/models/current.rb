class Current < ActiveSupport::CurrentAttributes
  attribute :business
  attribute :chat_mode

  def business_id
    business&.id
  end

  def business_id!
    business_id || raise(Tenancy::TenantNotSetError, "No current business has been set")
  end
end
