require_relative "base"

module SpeechToText
  class MockClient < Base
    attr_reader :last_audio, :last_content_type

    def initialize(text: "olá bento", status: 200)
      @text = text
      @status = status
      @last_audio = nil
      @last_content_type = nil
    end

    def transcribe(audio, content_type:)
      @last_audio = audio
      @last_content_type = content_type
      body = @status.between?(200, 299) ? { "text" => @text } : { "error" => { "message" => "STT failed" } }
      SpeechToText::Response.new(@status, body)
    end
  end
end
