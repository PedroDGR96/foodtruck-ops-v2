module Tenancy
  class TenantNotSetError < StandardError; end

  module_function

  def with_business(business_or_id)
    business_id = business_or_id.respond_to?(:id) ? business_or_id.id : business_or_id
    raise TenantNotSetError, "A business is required for tenant-scoped work" if business_id.blank?

    business = business_or_id.respond_to?(:id) ? business_or_id : Business.find(business_id)
    raise TenantNotSetError, "Business not found" unless business.present?

    result = nil
    rethrow = false
    caught = nil
    Current.set(business: business) do
      previous = current_business_id
      ActiveRecord::Base.transaction(requires_new: true) do
        set_local!(business_id)
        caught = catch(:warden) do
          result = yield
          rethrow = true
          nil
        end
      end
      # Restore only AFTER the transaction/savepoint ended. Deferred statements
      # (e.g. a has_one_attached touch) run while the data is being committed,
      # still inside this transaction, and need the GUC set to pass the RLS
      # policies. At a top-level commit `SET LOCAL` reverts by itself; a
      # savepoint RELEASE keeps the value, so the explicit restore below is
      # what guarantees the GUC is cleared/restored once we are done.
      restore_business_id(previous)
      throw :warden, caught unless rethrow
    end
    result
  end

  def current_business_id
    ActiveRecord::Base.connection.select_value("SELECT current_setting('app.business_id', true)")
  end

  def set_local!(business_id)
    quoted_id = ActiveRecord::Base.connection.quote(business_id)
    ActiveRecord::Base.connection.execute("SET LOCAL app.business_id = #{quoted_id}")
  end

  def restore_business_id(previous)
    # Restore the outer tenant when one existed. When there was none, clear the
    # GUC: an outer transaction may still be open (savepoint path) and must not
    # inherit our tenant. This runs after the transaction ended, so deferred
    # statements have already committed with the tenant in place.
    if previous.present?
      set_local!(previous)
    else
      ActiveRecord::Base.connection.execute("RESET app.business_id")
    end
  end
end
