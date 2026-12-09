# frozen_string_literal: true

# The adapter seam's registry (T13-A). Maps each provider key the settings
# vocabulary allows (`IntegrationSetting::PROVIDER_KEYS`) to the adapter class
# that implements its contract, so the rest of the app can resolve a provider
# by key and never name a concrete class. Real providers slot in later by
# adding a subclass here.
#
# The registry is what makes the conformance harness meaningful: "every
# registered adapter" is exactly `Adapters::ADAPTERS.values`, and the harness
# runs against all of them — so a new adapter cannot land without proving it
# returns the documented shapes. A registry that the harness did not read would
# be the same asymmetry as a guard that appears to cover a surface and does not.
module Adapters
  ADAPTERS = {
    "payment_gateway" => MockPaymentGateway,
    "messaging" => MockMessagingProvider,
    "fiscal" => MockFiscalProvider,
    "marketplace" => MockMarketplaceProvider,
    "maps" => MockMapsProvider
  }.freeze
end
