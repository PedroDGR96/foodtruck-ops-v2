require_relative "base"
require_relative "client"

module SpeechToText
  module Registry
    DEFAULT_KEY = :whisper

    class << self
      def register(key, client)
        internal[key] = client
      end

      def adapter_for(key)
        internal.fetch(key) { raise SpeechToText::Error, "No SpeechToText client registered for #{key}" }
      end

      def enabled?
        ENV["STT_ENABLED"] == "1"
      end

      def reset!
        @internal = nil
      end

      private

      def internal
        @internal ||= { DEFAULT_KEY => SpeechToText::Client.new }
      end
    end
  end
end
