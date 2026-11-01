# Resolves per-tenant integration credentials for the adapter boundary. The
# gateway/marketplace adapters receive a settings hash; this is the single
# place that reads the tenant-scoped IntegrationSetting row, so RLS stays
# enforced at the service boundary instead of leaking credentials by accident.
class IntegrationSettings
  DEFAULT_CURRENCY = "BRL".freeze

  def self.payment_settings
    base_settings("payment_gateway")
  end

  def self.marketplace_settings(merchant_id:, platform:)
    settings = base_settings("marketplace")
    settings.update(merchant_id: merchant_id, platform: platform)
    settings
  end

  def self.base_settings(provider_key)
    row = IntegrationSetting.enabled.find_by(provider_key: provider_key)
    settings = { currency: DEFAULT_CURRENCY }
    settings.update(row.credentials.deep_symbolize_keys) if row
    settings
  end
end
