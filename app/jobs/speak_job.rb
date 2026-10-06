class SpeakJob < ApplicationJob
  queue_as :default

  # Redis list drained by the host-side bridge (bin/bento-speaker-daemon). Key
  # is shared because the container's Redis (db0) is the host port 6382.
  SPEAK_LIST = "bento:tts:speak"

  # The voice path is OFF at M0. Only when TTS_ENABLED is set does this job hand
  # the assistant reply to the host speakers: it detects the espeak-ng language
  # and pushes a {lang, text} payload onto the shared Redis list. When disabled
  # the job is inert (nothing is pushed, nothing needs to run).
  def perform(text)
    return unless ENV["TTS_ENABLED"].present?

    payload = { lang: BentoTts.detect_lang(text.to_s), text: text.to_s }
    Sidekiq.redis { |connection| connection.lpush(SPEAK_LIST, JSON.generate(payload)) }
  end
end
