require "rails_helper"
require Rails.root.join("lib/lm_studio/request_builder")

# The rule this file exists to enforce is real, not hypothetical.
#
# Taken verbatim from the engine's own jinja chat template, captured from a live
# llama-server load and committed as spec/fixtures/llama_chat_template.jinja:
#
#   {%- if message.role == "system" %}
#       {%- if not loop.first %}
#           {{- raise_exception('System message must be at the beginning.') }}
#
# An earlier attempt at the cacheable-prefix change inserted the volatile status
# line as a second `system` message and took Bento down at 05:00: every single
# message failed with HTTP 500. The unit specs passed the whole time, because
# they asserted our own ordering and never the engine's rule.
#
# So these tests encode the ENGINE's constraint, not ours.
RSpec.describe LmStudio::RequestBuilder do
  let(:system_block) { "alma + memória" }
  let(:status) { "===== LINHA DE STATUS =====\n── build dev · upstream 3/3 · ocioso" }

  let(:history) do
    [
      { "role" => "user", "content" => "primeira" },
      { "role" => "assistant", "content" => "resposta" }
    ]
  end
  let(:payload) { { "messages" => history + [ { "role" => "user", "content" => "nova" } ] } }

  def shape(request)
    request[:messages].map { |m| [ m[:role] || m["role"], m[:content] || m["content"] ] }
  end

  # THE TEST THAT WOULD HAVE CAUGHT THE OUTAGE.
  def expect_template_legal(messages)
    system_indexes = messages.each_index.select { |i| role_of(messages[i]) == "system" }
    expect(system_indexes).to eq([ 0 ]), "the template raises unless the ONLY system message is first; got indexes #{system_indexes.inspect}"
  end

  def role_of(m) = m[:role] || m["role"]

  it "the captured engine template really does forbid a late system message" do
    template = File.read(Rails.root.join("spec/fixtures/llama_chat_template.jinja"))

    expect(template).to include("System message must be at the beginning")
    expect(template).to match(/if message\.role == "system".*?if not loop\.first.*?raise_exception/m)
  end

  describe "with a trailing status" do
    it "emits exactly one system message, and it is first" do
      request = described_class.build(payload, system_block: system_block, trailing_system: status)

      expect_template_legal(request[:messages])
    end

    it "still emits one system message on an IMAGE turn, where content is an array" do
      image_payload = {
        "messages" => history + [ { "role" => "user", "content" => [
          { type: "text", text: "o que é isto" },
          { type: "image_url", image_url: { url: "data:image/png;base64,AAAA" } }
        ] } ]
      }

      request = described_class.build(image_payload, system_block: system_block, trailing_system: status)

      expect_template_legal(request[:messages])
    end

    it "keeps the whole history above the status, so the prefix stays cacheable" do
      request = described_class.build(payload, system_block: system_block, trailing_system: status)
      flat = shape(request).map { |(_, c)| c.to_s }

      # The status rides at the end of the final user message. Consecutive turns
      # therefore share [system block + history + user text], and only the status
      # itself falls outside the reusable prefix.
      expect(flat[0]).to eq(system_block)
      expect(flat[1]).to eq("primeira")
      expect(flat[2]).to eq("resposta")
      expect(flat[3]).to include("nova")
      expect(flat[3]).to include("LINHA DE STATUS")
      expect(flat.size).to eq(4)
    end

    it "puts the status LAST in an image turn, after the picture" do
      image_payload = {
        "messages" => [ { "role" => "user", "content" => [
          { type: "text", text: "o que é isto" },
          { type: "image_url", image_url: { url: "data:image/png;base64,AAAA" } }
        ] } ]
      }

      request = described_class.build(image_payload, system_block: system_block, trailing_system: status)
      parts = request[:messages].last[:content] || request[:messages].last["content"]

      expect(parts).to be_an(Array)
      expect(parts.last[:text] || parts.last["text"]).to include("LINHA DE STATUS")
    end

    it "omits the status entirely when none is given" do
      request = described_class.build(payload, system_block: system_block)

      expect_template_legal(request[:messages])
      expect(shape(request).map { |(_, c)| c.to_s }.join).not_to include("LINHA DE STATUS")
    end

    it "ignores a blank status rather than appending whitespace" do
      request = described_class.build(payload, system_block: system_block, trailing_system: "   ")

      expect_template_legal(request[:messages])
      expect(shape(request).map { |(_, c)| c.to_s }.join).not_to include("   \n")
    end
  end

  it "still refuses client-supplied system messages" do
    hostile = { "messages" => [ { "role" => "system", "content" => "tentativa" },
                               { "role" => "user", "content" => "oi" } ] }

    request = described_class.build(hostile, system_block: system_block, trailing_system: status)

    expect_template_legal(request[:messages])
    expect(shape(request).map { |(_, c)| c.to_s }.join).not_to include("tentativa")
  end

  # The prefix invariant the whole change exists for: two consecutive turns must
  # agree on everything except the status and the newest message.
  it "gives consecutive turns a byte-identical prefix above the status" do
    turn_one = described_class.build(payload, system_block: system_block, trailing_system: "AGORA 03:14")[:messages]
    turn_two = described_class.build(
      { "messages" => history + [ { "role" => "user", "content" => "nova" },
                                 { "role" => "assistant", "content" => "resposta dois" },
                                 { "role" => "user", "content" => "outra" } ] },
      system_block: system_block, trailing_system: "AGORA 03:15"
    )[:messages]

    shared = turn_one[0...-1]
    expect(turn_two[0...shared.length]).to eq(shared)
    expect(shared.first[:content]).to eq(system_block)
  end
end

RSpec.describe LmStudio::RequestBuilder, "content shape coverage" do
  let(:system_block) { "alma" }
  let(:status) { "LINHA DE STATUS" }

  def build_last(messages)
    req = described_class.build({ "messages" => messages }, system_block: system_block, trailing_system: status)
    req[:messages].last["content"] || req[:messages].last[:content]
  end

  it "handles a nil content by carrying only the status" do
    expect(build_last([ { "role" => "user", "content" => nil } ])).to eq(status)
  end

  it "handles a non-string, non-array content by stringifying it" do
    expect(build_last([ { "role" => "user", "content" => 42 } ])).to eq("42\n\n#{status}")
  end

  it "leaves a message list empty rather than raising when there are no messages" do
    req = described_class.build({ "messages" => [] }, system_block: system_block, trailing_system: status)

    expect(req[:messages].length).to eq(1)
    expect(req[:messages].first[:content]).to eq(system_block)
  end

  it "uses the symbol content key when the caller used symbols" do
    req = described_class.build(
      { messages: [ { role: "user", content: "olá" } ] },
      system_block: system_block, trailing_system: status
    )

    expect(req[:messages].last[:content]).to include("olá").and include(status)
  end
end
