require "rails_helper"

RSpec.describe "Bento chat image upload contract" do
  let(:source) { Rails.root.join("app/javascript/controllers/bento_chat_controller.js").read }

  it "blocks sends while an image upload is pending" do
    expect(source).to include("this.uploadingImage = true")
    expect(source).to include("if (this.uploadingImage)")
    expect(source).to include("this.inputTarget.disabled = true")
  end

  it "wires MediaRecorder to the local STT endpoint and composer" do
    expect(source).to include("navigator.mediaDevices.getUserMedia({ audio: true })")
    expect(source).to include("new window.MediaRecorder")
    expect(source).to include('fetch("/v1/chat/transcribe"')
    expect(source).to include('"Content-Type": blob.type')
    expect(source).to include("this.inputTarget.value = current ? `${current} ${text}` : text")
    expect(source).to include('this.consoleLine(`[audio] erro de transcrição (HTTP ${response.status})`, "err")')
  end

  it "keeps the image until a completion succeeds and restores input after upload outcomes" do
    completions_body = source[/  completionsBody\(text\) \{\n(.*?)\n  \}\n\n  runCommand/m, 1]

    expect(completions_body).to include("body.image_id = pending.id")
    expect(completions_body).not_to include("this.pendingImage = null")
    expect(source).to include("this.clearPendingImage()")
    expect(source).to include("this.finishImageUpload()")
    expect(source.scan("this.finishImageUpload()").length).to be >= 3
  end
end
