require_relative "base"

module LmStudio
  # Adapter selection mirroring the family's AdapterRegistry::Registry: the
  # real client is the default under :lm_studio; specs register a mock in its
  # place and reset! to restore it.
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
        @internal ||= { DEFAULT_KEY => LmStudio::Client.new }
      end
    end
  end
end
