require "rails_helper"

RSpec.describe BentoPromptJob, type: :job do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  around do |example|
    LmStudio::Registry.reset!
    example.run
  ensure
    LmStudio::Registry.reset!
  end

  def tenancy(&block)
    Tenancy.with_business(business, &block)
  end

  def mock_reply(content: "Olá, tudo em ordem.", model: LmStudio::DEFAULT_MODEL, reasoning: nil)
    message = { "role" => "assistant", "content" => content }
    message["reasoning_content"] = reasoning if reasoning
    {
      "id" => "mock-chatcmpl-2",
      "model" => model,
      "choices" => [ { "message" => message } ]
    }
  end

  def prompt_payload(text = "oi bento")
    {
      "model" => "bento-mvp",
      "messages" => [ { "role" => "user", "content" => text } ],
      "max_tokens" => 1600,
      "temperature" => 0.85
    }
  end

  def run(business_id, user_message_id, payload: prompt_payload, mode: "smart")
    described_class.perform_now(business_id, user_message_id, "chat_mode" => mode, "payload" => payload)
  end

  it "persists the assistant reply, links it to the prompt, and marks the prompt succeeded" do
    mock = LmStudio::MockClient.new(reply: mock_reply)
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, user: owner, role: "user", content: "oi bento",
                           generation_status: BentoMessage::GENERATION_QUEUED)
    end
    clear_enqueued_jobs

    expect { run(business.id, user_message.id) }.not_to raise_error

    tenancy do
      user_message.reload
      assistant = BentoMessage.where(role: "assistant").last
      expect(user_message.generation_status).to eq("succeeded")
      expect(user_message.generation_error).to be_nil
      expect(assistant.content).to eq("Olá, tudo em ordem.")
      expect(assistant.original_message_id).to eq(user_message.id)
      expect(assistant.model).to eq(LmStudio::DEFAULT_MODEL)
    end
    # TTS_ENABLED unset -> speech must not be enqueued from the job.
    assert_no_enqueued_jobs only: SpeakJob
  end

  it "enqueues speech for the freshly persisted assistant when TTS_ENABLED is set" do
    mock = LmStudio::MockClient.new(reply: mock_reply(content: "Fala aí, chefe."))
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    previous = ENV["TTS_ENABLED"]
    ENV["TTS_ENABLED"] = "1"
    begin
      clear_enqueued_jobs
      run(business.id, user_message.id)
      assert_enqueued_jobs 1, only: SpeakJob
      expect(enqueued_jobs.first[:args]).to eq([ "Fala aí, chefe." ])
    ensure
      previous.nil? ? ENV.delete("TTS_ENABLED") : ENV["TTS_ENABLED"] = previous
    end
  end

  it "keeps everything inside the prompt's own business (RLS isolation)" do
    other_business = create(:business, name: "Outra Empresa")
    mock = LmStudio::MockClient.new(reply: mock_reply)
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    run(business.id, user_message.id)

    tenancy do
      expect(BentoMessage.where(role: "assistant").count).to eq(1)
    end
    expect(Tenancy.with_business(other_business) { BentoMessage.count }).to eq(0)
  end

  it "sets the request mode so the fallback router picks the Fast chain" do
    primary = LmStudio::MockClient.new(status: 200)
    spare = LmStudio::MockClient.new(reply: mock_reply(content: "fast"))
    client = LmStudio::FallbackClient.new(
      primary: primary,
      spares: [ { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: spare, vision: true } ]
    )
    LmStudio::Registry.register(:lm_studio, client)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    run(business.id, user_message.id, mode: "fast")

    expect(primary.last_payload).to be_nil
    expect(spare.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
  end

  it "never shows reasoning_content as the visible answer" do
    mock = LmStudio::MockClient.new(
      reply: mock_reply(content: "", reasoning: "Pensei nisso com calma e a resposta é essa.")
    )
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    run(business.id, user_message.id)

    tenancy do
      assistant = BentoMessage.where(role: "assistant").last
      # The reasoning is private thinking. It may be stored on the row, but it
      # must never become the text Bento "says" in the console.
      expect(assistant&.content.to_s).not_to include("Pensei nisso")
      expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end
  end

  it "retries once with a larger budget and keeps the real answer" do
    first = mock_reply(content: "", reasoning: "raciocínio que consumiu o orçamento")
    second = mock_reply(content: "A resposta de verdade, com espaço para caber.")
    mock = LmStudio::MockClient.new(replies: [ first, second ])
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    run(business.id, user_message.id)

    tenancy do
      expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
      expect(BentoMessage.where(role: "assistant").last.content).to eq("A resposta de verdade, com espaço para caber.")
    end
    sent_budget = mock.last_payload[:max_tokens] || mock.last_payload["max_tokens"]
    expect(sent_budget.to_i).to be >= 8192
  end

  it "fails with a stated reason when content and reasoning_content are both empty" do
    mock = LmStudio::MockClient.new(reply: mock_reply(content: ""))
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    run(business.id, user_message.id)

    tenancy do
      row = user_message.reload
      expect(row.generation_status).to eq(BentoMessage::GENERATION_FAILED)
      expect(row.generation_error).to be_present
      expect(BentoMessage.where(role: "assistant").count).to eq(0)
    end
  end

  it "does not switch an already-succeeded prompt (idempotent replay)" do
    mock = LmStudio::MockClient.new(reply: mock_reply)
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end
    clear_enqueued_jobs

    2.times { run(business.id, user_message.id) }

    tenancy do
      expect(BentoMessage.where(role: "assistant").count).to eq(1)
    end
  end

  it "fails permanently on a non-retryable upstream error and reports the reason" do
    mock = LmStudio::MockClient.new(reply: { "error" => { "message" => "context too big" } }, status: 422)
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    expect { run(business.id, user_message.id) }.not_to raise_error

    tenancy do
      user_message.reload
      expect(user_message.generation_status).to eq("failed")
      expect(user_message.generation_error).to include("HTTP 422")
      expect(BentoMessage.where(role: "assistant")).to be_empty
    end
  end

  it "leaves a retryable failure in flight for Sidekiq backoff, nothing persisted" do
    mock = LmStudio::MockClient.new(reply: { "error" => { "message" => "mi50: at concurrency limit" } }, status: 502)
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end

    expect { run(business.id, user_message.id) }.to raise_error(/upstream HTTP 502/)

    tenancy do
      user_message.reload
      expect(user_message.generation_status).to eq("running")
      expect(BentoMessage.where(role: "assistant")).to be_empty
    end
  end

  it "retries, instead of silently dropping, a prompt row not yet visible (web-commit race)" do
    LmStudio::Registry.register(:lm_studio, LmStudio::MockClient.new)

    expect { run(business.id, "00000000-0000-0000-0000-000000000000") }
      .to raise_error(StandardError, /ainda não visível/)
  end

  it "no-ops the exhausted callback when the prompt row itself is gone" do
    job_payload = { "business_id" => business.id,
                    "args" => [ business.id, "00000000-0000-0000-0000-000000000000", {} ] }

    expect { described_class.mark_exhausted(job_payload, StandardError.new("boom up")) }
      .not_to raise_error
  end

  it "marks the prompt failed when Sidekiq gives up on the retries" do
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end
    job_payload = { "business_id" => business.id, "args" => [ business.id, user_message.id, {} ] }

    described_class.mark_exhausted(job_payload, StandardError.new("boom up"))

    tenancy do
      user_message.reload
      expect(user_message.generation_status).to eq("failed")
      expect(user_message.generation_error).to include("boom up")
    end
  end

  it "marks the prompt failed even when the args arrive ActiveJob-wrapped" do
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end
    wrapped_job_payload = {
      "business_id" => business.id,
      "args" => [ {
        "job_class" => "BentoPromptJob",
        "arguments" => [ business.id, user_message.id, { "chat_mode" => "fast" } ],
        "locale" => "pt-BR"
      } ]
    }

    described_class.mark_exhausted(wrapped_job_payload, StandardError.new("upstream dead"))

    tenancy do
      user_message.reload
      expect(user_message.generation_status).to eq("failed")
      expect(user_message.generation_error).to include("upstream dead")
    end
  end

  it "skips the exhausted callback when the row or args are missing" do
    expect do
      described_class.mark_exhausted({ "business_id" => business.id, "args" => [] }, StandardError.new)
      described_class.mark_exhausted({ "business_id" => nil, "args" => [ business.id, "x" ] }, StandardError.new)
    end.not_to raise_error
  end

  it "keeps idempotency when a racing attempt already persisted the assistant row" do
    mock = LmStudio::MockClient.new(reply: mock_reply(content: "resposta duplicada?"))
    LmStudio::Registry.register(:lm_studio, mock)
    user_message = tenancy do
      BentoMessage.create!(business: business, role: "user", content: "oi", generation_status: "queued")
    end
    tenancy do
      BentoMessage.create!(business: business, role: "assistant", content: "resposta original",
                           original_message: user_message)
    end
    allow(BentoMessage).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique, "duplicate")

    expect { run(business.id, user_message.id) }.not_to raise_error

    tenancy do
      user_message.reload
      expect(user_message.generation_status).to eq("succeeded")
      expect(BentoMessage.where(role: "assistant").count).to eq(1)
      expect(BentoMessage.where(role: "assistant").first.content).to eq("resposta original")
    end
  end

  describe "ferramentas (@tool)" do
    def tool_user_message!
      tenancy do
        BentoMessage.create!(business: business, role: "user", content: "usa a ferramenta world",
                             generation_status: "queued")
      end
    end

    it "executa a chamada, realimenta o resultado e persiste a resposta final sem o marcador" do
      mock = LmStudio::MockClient.new(replies: [
        mock_reply(content: "@tool:world\n\nEstou no servidor."),
        mock_reply(content: "Fiquei de olho no mapa. Estou em #{business.name}.")
      ])
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tool_user_message!

      run(business.id, user_message.id)

      tenancy do
        expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
        assistant = BentoMessage.where(role: "assistant").last
        expect(assistant.content).to include(business.name)
        expect(assistant.content).not_to include("@tool:")
      end
      expect(mock.payloads.size).to eq(2)
      follow = mock.payloads.last
      expect(follow[:messages].last[:role]).to eq("user")
      expect(follow[:messages].last[:content]).to include("@world:")
    end

    it "roda no máximo MAX_ROUNDS rodadas e remove chamadas sem execução do visível" do
      replies = 4.times.map { mock_reply(content: "@tool:status\npronto") }
      mock = LmStudio::MockClient.new(replies: replies)
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tool_user_message!

      run(business.id, user_message.id)

      # initial chat + MAX_ROUNDS follow-ups, without looping forever
      expect(mock.payloads.size).to eq(1 + BentoTool::MAX_ROUNDS)
      tenancy do
        assistant = BentoMessage.where(role: "assistant").last
        expect(assistant.content).to eq("pronto")
        expect(assistant.content).not_to include("@tool:")
      end
    end

    it "limita a MAX_TOOLS_PER_REPLY ferramentas numa mesma resposta" do
      content = 6.times.map { "@tool:status" }.join("\n")
      mock = LmStudio::MockClient.new(replies: [
        mock_reply(content: content),
        mock_reply(content: "muitas ferramentas, sem problema.")
      ])
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tool_user_message!

      run(business.id, user_message.id)

      follow = mock.payloads.last
      expect(follow[:messages].last[:content].scan("@status:").size)
        .to eq(BentoTool::MAX_TOOLS_PER_REPLY)
    end

    it "devolve o erro de uma ferramenta desconhecida e mesmo assim termina" do
      mock = LmStudio::MockClient.new(replies: [
        mock_reply(content: "@tool:nonsense {}\nme ajude"),
        mock_reply(content: "Essa ferramenta não existe por aqui.")
      ])
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tool_user_message!

      run(business.id, user_message.id)

      follow = mock.payloads.last
      expect(follow[:messages].last[:content]).to include("FALHA:")
      expect(follow[:messages].last[:content]).to include("ferramenta desconhecida")
      tenancy do
        expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
      end
    end

    it "não roda loop quando o upstream falha na primeira chamada" do
      mock = LmStudio::MockClient.new(reply: { "error" => { "message" => "mi50 busy" } }, status: 502)
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tool_user_message!

      expect { run(business.id, user_message.id) }.to raise_error(/upstream HTTP 502/)

      expect(mock.payloads.size).to eq(1)
    end

    it "recusa memory_add para sessão somente-leitura e o modelo vê a FALHA" do
      reader = Tenancy.with_business(business) { create(:user, :read_only, business: business) }
      mock = LmStudio::MockClient.new(replies: [
        mock_reply(content: "@tool:memory_add {\"kind\":\"belief\",\"text\":\"quero gravar isto\"}\nvou gravar"),
        mock_reply(content: "Entendi — não gravei, esta sessão é só leitura.")
      ])
      LmStudio::Registry.register(:lm_studio, mock)
      user_message = tenancy do
        BentoMessage.create!(business: business, user: reader, role: "user",
                             content: "grava algo pra ti", generation_status: BentoMessage::GENERATION_QUEUED)
      end

      run(business.id, user_message.id)

      follow = mock.payloads.last
      expect(follow[:messages].last[:content]).to include("FALHA:")
      expect(follow[:messages].last[:content]).to include("somente-leitura")
      tenancy do
        expect(BentoSelfNotes.read).not_to include("quero gravar isto")
        expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
      end
    end
  end
end
