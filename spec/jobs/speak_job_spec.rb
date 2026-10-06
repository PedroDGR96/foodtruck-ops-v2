require "rails_helper"

RSpec.describe SpeakJob, type: :job do
  def at_env(value)
    previous = ENV["TTS_ENABLED"]
    value.nil? ? ENV.delete("TTS_ENABLED") : ENV["TTS_ENABLED"] = value
    yield
  ensure
    previous.nil? ? ENV.delete("TTS_ENABLED") : ENV["TTS_ENABLED"] = previous
  end

  it "does nothing when TTS_ENABLED is unset" do
    at_env(nil) do
      expect(Sidekiq).not_to receive(:redis)
      expect { described_class.perform_now("olá bento") }.not_to raise_error
    end
  end

  it "pushes a {lang, text} JSON payload onto the speak list when enabled" do
    connection = double("redis")
    expect(Sidekiq).to receive(:redis).and_yield(connection)
    expect(connection).to receive(:lpush)
      .with("bento:tts:speak", '{"lang":"pt-BR","text":"olá tudo bem"}')

    at_env("1") { described_class.perform_now("olá tudo bem") }
  end

  it "detects en-US for english text when enabled" do
    connection = double("redis")
    expect(Sidekiq).to receive(:redis).and_yield(connection)
    expect(connection).to receive(:lpush)
      .with("bento:tts:speak", '{"lang":"en-US","text":"the cat and the hat"}')

    at_env("1") { described_class.perform_now("the cat and the hat") }
  end
end
