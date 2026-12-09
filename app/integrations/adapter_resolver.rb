# frozen_string_literal: true

# AdapterResolver extends the AdapterResolver seam behind a chain
# (mock → primary → backup at the resolver level) and a failover
# classification (error class → :retryable | :permanent). Loop-deployable,
# offline-gated: pure logic + specs, no real providers, no db schema.
#
# The `Adapters::ADAPTERS` registry (the conformance harness source) is left
# unchanged so its contract test stays green: this resolver lives *beside*
# `Adapters` and reads it. Provider-specific chains are declared in `CHAINS`.
module AdapterResolver
  # Errors that may be retried against a different provider.
  RETRYABLE_ERRORS = [
    Net::OpenTimeout,
    Net::ReadTimeout,
    Net::WriteTimeout,
    SocketError,
    Errno::ECONNREFUSED,
    Errno::ECONNRESET,
    Errno::ETIMEDOUT,
    Errno::EHOSTUNREACH
  ].freeze

  DEFAULT_MODE = ENV.fetch("INTEGRATION_ADAPTER_MODE", "mock").freeze

  # Ordered attempt list per provider. `primary`/`backup` are nil until the
  # operator wires a real adapter (MercadoPagoGateway and friends); the mock
  # is always present as the last safety net.
  def self.single(key)
    { mock: Adapters::ADAPTERS[key.to_s], primary: nil, backup: nil }.freeze
  end
  CHAINS = {
    "payment_gateway" => {
      mock: MockPaymentGateway,
      primary: MercadoPagoGateway,
      backup: MpOutageRescueGateway
    }.freeze,
    "messaging" => single(:messaging),
    "fiscal" => single(:fiscal),
    "marketplace" => single(:marketplace),
    "maps" => single(:maps)
  }.freeze


  class << self
    def mode(business = nil)
      if business.respond_to?(:integration_adapter_mode)
        return business.integration_adapter_mode.to_s
      end
      if business.respond_to?(:adapter_mode)
        return business.adapter_mode.to_s
      end
      if business.respond_to?(:integration_setting_override_mode)
        return business.integration_setting_override_mode.to_s
      end
      DEFAULT_MODE
    end

    # Manual owner-forced backup switch. Persists on the business only when the
    # operator-owned column exists (read surface here; the column itself is
    # operator-owned, per the ticket's db-freeze constraint).
    def override?(business)
      return false unless business

      begin
        if business.respond_to?(:payment_provider_override?) && business.public_send(:payment_provider_override?)
          return true
        end
      rescue NoMethodError
        # fall through to attribute-style reads below
      end
      begin
        if business.respond_to?(:payment_provider_override)
          return !!business.payment_provider_override
        end
      rescue NoMethodError
        return false
      end
      if business.respond_to?(:force_backup_provider?)
        return !!business.force_backup_provider?
      end
      false
    end

    def chain_for(provider_key)
      CHAINS.fetch(provider_key.to_s) do
        { mock: Adapters::ADAPTERS[provider_key.to_s], primary: nil, backup: nil }
      end
    end

    def failover_chain(business, provider_key)
      chain = chain_for(provider_key)
      ordered =
        if override?(business)
          [ chain[:backup], chain[:primary], chain[:mock] ]
        elsif mode(business) == "live"
          [ chain[:primary], chain[:backup], chain[:mock] ]
        else
          [ chain[:mock] ]
        end

      ordered.compact
    end

    def resolve(business, provider_key)
      failover_chain(business, provider_key).first
    end
    alias resolve_for_authorize resolve

    def failover_classification(error)
      return :permanent unless error.is_a?(StandardError)

      if RETRYABLE_ERRORS.any? { |klass| error.is_a?(klass) }
        return :retryable
      end

      message = error.message.to_s
      return :retryable if message.match?(/5\d\d|timeout|network|connection|temporar/i)
      # declines / card rejections / other card rejections are never failover-worthy
      :permanent
    end

    # Helpers consumed by tests and the (future) controller wiring ticket.
    def mock_for(provider_key) = chain_for(provider_key)[:mock]
    def primary_for(provider_key) = chain_for(provider_key)[:primary]
    def backup_for(provider_key) = chain_for(provider_key)[:backup]
  end
end
