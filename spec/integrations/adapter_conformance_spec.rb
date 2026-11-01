require "rails_helper"

# T13-A — the adapter conformance harness.
#
# The redesign found the adapter seam to be "a contract with no conformance
# test": five provider contracts raise NotImplementedError and the mocks return
# documented Hash shapes, but nothing proved a future real adapter keeps them.
# This runs the shared "a conforming adapter" examples against every entry in
# `Adapters::ADAPTERS`, so a new adapter or a changed shape fails the suite.
RSpec.describe "adapter conformance" do
  it "registers exactly the provider keys the settings vocabulary allows" do
    aggregate_failures "registry completeness" do
      expect(Adapters::ADAPTERS.keys).to match_array(IntegrationSetting::PROVIDER_KEYS)
      expect(AdapterConformance::CASES.keys).to match_array(Adapters::ADAPTERS.keys)
    end
  end

  Adapters::ADAPTERS.each_key do |adapter_key|
    it_behaves_like "a conforming adapter", adapter_key
  end
end
