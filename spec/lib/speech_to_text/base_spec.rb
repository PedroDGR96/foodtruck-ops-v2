require "rails_helper"

RSpec.describe SpeechToText::Base do
  it "requires subclasses to implement transcription" do
    expect { described_class.new.transcribe("audio", content_type: "audio/webm") }.to raise_error(NotImplementedError)
  end
end
