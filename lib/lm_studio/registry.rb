require_relative "base"
require_relative "fallback_client"

module LmStudio
  # Adapter selection mirroring the family's AdapterRegistry::Registry: the
  # default under :lm_studio is the fallback wrapper over the real client
  # (spares from BENTO_FALLBACK_MODELS or the approved .85/.245 defaults);
  # LM_STUDIO_MOCK=1
  # swaps in the deterministic mock (for local curl demos and acceptance
  # checks); specs register a mock in its place and reset! to restore it.
  module Registry
    DEFAULT_KEY = :lm_studio

    class << self
      def register(key, client)
        internal[key] = client
      end

      def adapter_for(key)
        internal.fetch(key) { raise LmStudio::Error, "No LmStudio client registered for #{key}" }
      end

      def reset!
        @internal = nil
      end

      private

      def internal
        @internal ||= if ENV["LM_STUDIO_MOCK"] == "1"
                        { DEFAULT_KEY => LmStudio::MockClient.new }
        else
                        { DEFAULT_KEY => LmStudio::FallbackClient.from_env }
        end
      end
    end
  end
end
