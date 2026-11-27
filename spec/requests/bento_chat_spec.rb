require "rails_helper"
require "tempfile"

RSpec.describe "BentoChat", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  around do |example|
    LmStudio::Registry.reset!
    SpeechToText::Registry.reset!
    example.run
  ensure
    LmStudio::Registry.reset!
    SpeechToText::Registry.reset!
  end

  def tenancy(&block)
    Tenancy.with_business(business, &block)
  end

  def hostname_for(user)
    local = user.email.to_s.split("@").first.to_s.downcase.tr("^a-z0-9", "")
    host = business.name.to_s.split.first.to_s.downcase
    "#{local}@#{host}"
  end

  def at_env(value)
    previous = ENV["TTS_ENABLED"]
    value.nil? ? ENV.delete("TTS_ENABLED") : ENV["TTS_ENABLED"] = value
    yield
  ensure
    previous.nil? ? ENV.delete("TTS_ENABLED") : ENV["TTS_ENABLED"] = previous
  end

  def stt_env(value)
    previous = ENV["STT_ENABLED"]
    value.nil? ? ENV.delete("STT_ENABLED") : ENV["STT_ENABLED"] = value
    yield
  ensure
    previous.nil? ? ENV.delete("STT_ENABLED") : ENV["STT_ENABLED"] = previous
  end

  def fallback_env(&block)
    previous = ENV["BENTO_FALLBACK_MODELS"]
    ENV["BENTO_FALLBACK_MODELS"] = LmStudio::FallbackClient::DEFAULT_FALLBACK_MODELS
    block.call
  ensure
    previous.nil? ? ENV.delete("BENTO_FALLBACK_MODELS") : ENV["BENTO_FALLBACK_MODELS"] = previous
  end

  describe "GET / (stealth console)" do
    it "serves the console to every role" do
      [ :owner, :cashier, :kitchen ].each do |role|
        user = tenancy { create(:user, role, business: business) }
        login_as user, scope: :user

        get "/"

        expect(response).to have_http_status(:ok)
        logout(:user)
      end
    end

    it "redirects unauthenticated guests to sign in" do
      get "/"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "renders a visible Send button wired to the form submit path" do
      login_as owner, scope: :user

      get "/"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="send"')
      expect(response.body).to match(/<button\b[^>]*type="submit"[^>]*id="send"/)
      expect(response.body).to include('data-action="submit->bento-chat#send"')
    end

    it "server-renders history as terminal lines and skips system rows" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "bento, resumo do dia")
        create(:bento_message, business: business, role: "assistant",
                               content: "hoje tem 3 pendências\ne depois o jantar",
                               reasoning_content: "recuperando agenda ativa",
                               model: "qwen3.8-27b-orcarouter-gsq-rco-uncensored")
        create(:bento_message, business: business, role: "system", content: "bloco injetado")
      end
      login_as owner, scope: :user

      get "/"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-controller="bento-chat"')
      expect(response.body).to include("#{hostname_for(owner)}:~$")
      expect(response.body).to include("session/#{owner.id.to_s.last(4)}")
      expect(response.body).to include("bento, resumo do dia")
      expect(response.body).to include("=> hoje tem 3 pendências")
      expect(response.body).to include("=> e depois o jantar")
      expect(response.body).to include("[stderr] recuperando agenda ativa")
      expect(response.body).not_to include("bloco injetado")
      expect(response.body).not_to include("textarea")
      expect(response.body).not_to include('type="file"')
    end

    it "targets ~50 rendered lines and ignores system rows for the cap" do
      tenancy do
        60.times do |i|
          create(:bento_message, business: business, role: "user", user_id: owner.id,
                                 content: "linha #{i}", created_at: Time.current - (60 - i).minutes)
        end
        create(:bento_message, business: business, role: "system", content: "bloco injetado", created_at: Time.current)
      end
      login_as owner, scope: :user

      get "/"

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('class="ln').size).to eq(50)
      expect(response.body).to include("linha 10")
      expect(response.body).not_to include("linha 9")
    end

    it "defaults the theme seam to matrix" do
      login_as owner, scope: :user

      get "/"

      expect(response.body).to include('data-theme="matrix"')
    end

    it "reads an alternate theme from the business settings seam" do
      tenancy { business.update!(settings: { "bento" => { "ui" => { "theme" => "vapor" } } }) }
      login_as owner, scope: :user

      get "/"

      expect(response.body).to include('data-theme="vapor"')
    end

    it "defaults the phone speech seam to on" do
      login_as owner, scope: :user

      get "/"

      expect(response.body).to include("data-bento-chat-speech=\"true\"")
    end

    it "turns the phone speech seam off from the business settings" do
      tenancy { business.update!(settings: { "bento" => { "ui" => { "speech" => false } } }) }
      login_as owner, scope: :user

      get "/"

      expect(response.body).to include("data-bento-chat-speech=\"false\"")
    end

    it "renders the image attachment control for phone and desktop" do
      login_as owner, scope: :user

      get "/"

      expect(response.body).to include('id="attach"')
      expect(response.body).to include('aria-label="anexar imagem"')
      expect(response.body).to include('data-action="click->bento-chat#pickImageToAttach"')
    end
  end

  describe "POST /v1/chat/transcribe" do
    let(:stt) { SpeechToText::MockClient.new }

    before do
      SpeechToText::Registry.register(:whisper, stt)
    end

    it "returns transcribed text for a bounded audio body" do
      login_as owner, scope: :user
      stt_env("1") do
        post "/v1/chat/transcribe", params: "audio-bytes", headers: { "CONTENT_TYPE" => "audio/webm" }
      end

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("text" => "olá bento")
      expect(stt.last_audio).to eq("audio-bytes")
      expect(stt.last_content_type).to eq("audio/webm")
    end

    # WHY THIS EXISTS. A speech engine returns what it INFERRED, and on input
    # with no speech in it -- music, a fan, a chair -- it invents fluent prose
    # without hedging. That text is inserted into the conversation as a message
    # from the USER, so an invention arrives attributed to Pedro with nothing
    # in Bento's context marking it as one.
    #
    # The endpoint therefore never returns a bare string. `unverified` says we
    # did not check it; `source` says which capture produced it, so a caller
    # can refuse a non-voice source outright. Dropping either key would
    # silently re-open the hole, which is why this is pinned rather than left
    # to a comment -- the comment is the reasoning, this is the guard.
    it "labels the transcript as unverified and names its source" do
      login_as owner, scope: :user
      stt_env("1") do
        post "/v1/chat/transcribe", params: "audio-bytes", headers: { "CONTENT_TYPE" => "audio/webm" }
      end

      payload = JSON.parse(response.body)
      expect(payload["unverified"]).to be(true)
      expect(payload["source"]).to eq("microphone")
    end

    it "returns 404 when STT is disabled" do
      login_as owner, scope: :user

      stt_env(nil) do
        post "/v1/chat/transcribe", params: "audio-bytes", headers: { "CONTENT_TYPE" => "audio/webm" }
      end

      expect(response).to have_http_status(:not_found)
      expect(stt.last_audio).to be_nil
    end

    it "rejects non-audio content and empty bodies" do
      login_as owner, scope: :user
      stt_env("1") do
        post "/v1/chat/transcribe", params: "not-audio", headers: { "CONTENT_TYPE" => "text/plain" }
        expect(response).to have_http_status(:unsupported_media_type)

        post "/v1/chat/transcribe", params: "", headers: { "CONTENT_TYPE" => "audio/webm" }
        expect(response).to have_http_status(:bad_request)
      end
    end

    it "returns 413 before calling the daemon for oversized audio" do
      login_as owner, scope: :user
      oversized = "x" * (BentoChatController::TRANSCRIPTION_LIMIT_BYTES + 1)

      stt_env("1") do
        post "/v1/chat/transcribe", params: oversized, headers: { "CONTENT_TYPE" => "audio/webm" }
      end

      expect(response).to have_http_status(:payload_too_large)
      expect(stt.last_audio).to be_nil
    end

    it "requires authentication" do
      stt_env("1") do
        post "/v1/chat/transcribe", params: "audio-bytes",
             headers: { "CONTENT_TYPE" => "audio/webm", "HTTP_ACCEPT" => "application/json" }
      end

      expect(response).to have_http_status(:unauthorized)
    end

    it "maps daemon failures to 502 without exposing an exception" do
      failing = SpeechToText::MockClient.new(status: 503)
      SpeechToText::Registry.register(:whisper, failing)
      login_as owner, scope: :user

      stt_env("1") do
        post "/v1/chat/transcribe", params: "audio-bytes", headers: { "CONTENT_TYPE" => "audio/mp4" }
      end

      expect(response).to have_http_status(:bad_gateway)
      expect(JSON.parse(response.body)).to eq("error" => { "message" => "STT upstream error" })
    end
  end

  describe "POST /v1/chat/look" do
    it "returns a typed consent-required look event" do
      login_as owner, scope: :user

      post "/v1/chat/look",
           params: { event: "look_requested", interval_seconds: 60 },
           as: :json

      expect(response).to have_http_status(:ok)
      payload = JSON.parse(response.body)
      expect(payload["event"]).to eq("look_requested")
      expect(payload["consent_required"]).to be(true)
      expect(payload["interval_seconds"]).to eq(60)
      expect(payload["request_id"]).to match(/\A[0-9a-f-]{36}\z/)
    end

    it "rejects intervals shorter than thirty seconds" do
      login_as owner, scope: :user

      post "/v1/chat/look",
           params: { event: "look_requested", interval_seconds: 5 },
           as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects intervals longer than thirty-six hundred seconds" do
      login_as owner, scope: :user

      post "/v1/chat/look",
           params: { event: "look_requested", interval_seconds: 3601 },
           as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects unknown events and requires authentication" do
      post "/v1/chat/look", params: { event: "camera_start" }, as: :json
      expect(response).to have_http_status(:unauthorized)

      login_as owner, scope: :user
      post "/v1/chat/look", params: { event: "camera_start" }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  # Runs the prompt job for the current enqueued BentoPromptJob in-place
  # (bypassing the test-adapter queue so any SpeakJob it enqueues stays in the
  # queue and can be asserted). The job wraps itself in the tenant, so this is
  # safe outside Sidekiq. Defined at the top describe so every chat spec runs
  # the job the same post-202 way.
  def run_prompt_job!
    entry = enqueued_jobs.find { |job| job[:job] == BentoPromptJob }
    raise "no BentoPromptJob enqueued" unless entry

    # Deserialize exactly like Sidekiq would: enqueued_jobs stores the
    # serialized argument form (with _aj_symbol_keys/_aj_ruby2_keywords
    # metadata), and passing that straight into perform would leak the
    # bookkeeping keys into the payload the adapter sees.
    args = ActiveJob::Arguments.deserialize(entry[:args])
    BentoPromptJob.new.perform(*args)
  end

  describe "POST /v1/chat/completions" do
    it "rejects unauthenticated requests" do
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it "defaults absent mode to smart when enqueuing the prompt job" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      allow(Current).to receive(:chat_mode=).and_call_original
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect(Current).to have_received(:chat_mode=).with("smart")
      expect(enqueued_jobs.first[:args].last["chat_mode"]).to eq("smart")
    end

    describe "max_tokens clamping" do
      def enqueued_max_tokens(params)
        post "/v1/chat/completions",
             params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] }.merge(params),
             as: :json
        enqueued_jobs.last[:args].last["payload"]["max_tokens"]
      end

      # CHANGED 2026-09-30 with the reasoning budget. These assert against the
      # constants rather than hard-coded numbers, so the contract and the spec
      # cannot drift apart again. The floor moved from 1_024 to 8_192 because
      # 2_000 was measured returning content:"" after 110s of pure reasoning, and
      # the default from 16_000 to 24_000 because 127 of 959 stored answers carry
      # >4000 chars of reasoning and the longest reply ever stored is 27_597
      # chars, which a 24k ceiling was cutting.
      it "raises a too-small budget to the floor so reasoning models still answer" do
        login_as owner, scope: :user
        # The measured empty-content failure was at 2_000, so the floor has to sit
        # above it — not merely above 1_024, which round-trips a failure.
        expect(enqueued_max_tokens({ max_tokens: 8 })).to eq(8_192)
        expect(enqueued_max_tokens({ max_tokens: 2_000 })).to eq(8_192)
      end

      it "keeps the floor clear of the budget that silently emptied the answer" do
        expect(BentoChatController::MIN_MAX_TOKENS).to be > 2_000
      end

      it "caps an absurdly large budget" do
        login_as owner, scope: :user
        expect(enqueued_max_tokens({ max_tokens: 10_000_000 })).to eq(BentoChatController::MAX_MAX_TOKENS)
      end

      it "gives the default budget real headroom over the old 1_600 ceiling" do
        # CHANGED 2026-10-05: was `to eq(24_000)`, a literal that went red when 45
        # messages of history moved the default to 50_000. The point of this
        # example is headroom over the ORIGINAL 1_600, not the current literal --
        # so assert that, and keep the exact value in the budget spec where the
        # per-token accounting lives.
        expect(BentoChatController::DEFAULT_MAX_TOKENS).to be > 24_000
      end

      it "leaves room for the longest reply ever stored" do
        # 27_597 chars is roughly 8k tokens; the ceiling must not be the thing
        # that truncates a real answer.
        expect(BentoChatController::MAX_MAX_TOKENS).to be >= 16_000
      end

      it "never clips a client asking for the default" do
        login_as owner, scope: :user
        expect(enqueued_max_tokens({ max_tokens: BentoChatController::DEFAULT_MAX_TOKENS }))
          .to eq(BentoChatController::DEFAULT_MAX_TOKENS)
      end

      it "defaults a missing, blank, or non-numeric budget instead of passing it through" do
        login_as owner, scope: :user
        d = BentoChatController::DEFAULT_MAX_TOKENS
        expect(enqueued_max_tokens({})).to eq(d)
        expect(enqueued_max_tokens({ max_tokens: "" })).to eq(d)
        expect(enqueued_max_tokens({ max_tokens: "banana" })).to eq(d)
        expect(enqueued_max_tokens({ max_tokens: -5 })).to eq(BentoChatController::MIN_MAX_TOKENS)
      end
    end

    it "preserves an explicit fast mode in the enqueued prompt job" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      allow(Current).to receive(:chat_mode=).and_call_original
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", mode: " FAST ", messages: [ { role: "user", content: "oi rápido" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect(Current).to have_received(:chat_mode=).with("fast")
      expect(enqueued_jobs.first[:args].last["chat_mode"]).to eq("fast")
    end

    it "defaults invalid and blank modes to smart when enqueuing" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      allow(Current).to receive(:chat_mode=).and_call_original
      login_as owner, scope: :user

      [ "unknown", "   " ].each do |mode|
        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "bento-mvp", mode: mode, messages: [ { role: "user", content: "oi" } ] },
             as: :json

        expect(response).to have_http_status(:accepted)
        expect(enqueued_jobs.first[:args].last["chat_mode"]).to eq("smart")
      end

      expect(Current).to have_received(:chat_mode=).with("smart").twice
    end

    it "routes Fast text through .245 then .85 without calling 27B" do
      primary = LmStudio::MockClient.new(status: 200)
      first = LmStudio::MockClient.new(status: 429, reply: { "error" => { "message" => "busy" } })
      second = LmStudio::MockClient.new(reply: { "choices" => [ { "message" => { "content" => "fast reply" } } ] })
      client = LmStudio::FallbackClient.new(
        primary: primary,
        spares: [
          { model: "qwen3.8-9b-distill-uncensored-heretic", client: first, vision: true },
          { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: second, vision: true }
        ]
      )
      LmStudio::Registry.register(:lm_studio, client)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", mode: "fast", messages: [ { role: "user", content: "rápido" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      expect(primary.last_payload).to be_nil
      expect(first.last_payload["model"]).to eq("qwen3.8-9b-distill-uncensored-heretic")
      expect(second.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
    end

    it "routes Smart text through 27B before the approved chain" do
      primary = LmStudio::MockClient.new(status: 502, reply: { "error" => { "message" => "27B busy" } })
      spare = LmStudio::MockClient.new(reply: { "choices" => [ { "message" => { "content" => "smart fallback" } } ] })
      client = LmStudio::FallbackClient.new(
        primary: primary,
        spares: [ { model: "qwen3.8-9b-heretic-uncensored-nvfp4", client: spare, vision: true } ]
      )
      LmStudio::Registry.register(:lm_studio, client)
      Current.reset
      allow(Current).to receive(:chat_mode=).and_call_original
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", mode: "smart", messages: [ { role: "user", content: "inteligente" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect(Current).to have_received(:chat_mode=).with("smart")
      run_prompt_job!
      expect(primary.last_payload[:model]).to eq("qwen3.8-27b-orcarouter-gsq-rco-uncensored")
      expect(spare.last_payload["model"]).to eq("qwen3.8-9b-heretic-uncensored-nvfp4")
    end

    it "returns 400 when no user message is provided" do
      login_as owner, scope: :user

      post "/v1/chat/completions", params: { model: "bento-mvp", messages: [] }, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "missing user message" } })
    end

    it "rejects non-JSON (form-encoded) bodies with 415 and persists nothing" do
      login_as owner, scope: :user
      expect(tenancy { BentoMessage.count }).to eq(0)

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] }

      expect(response).to have_http_status(:unsupported_media_type)
      expect(JSON.parse(response.body))
        .to eq({ "error" => { "message" => "content-type must be application/json" } })
      expect(tenancy { BentoMessage.count }).to eq(0)
    end

    # REGRESSION 2026-09-28. The recall digest samples the NEWEST messages, so it
    # changes on every turn. While it sat in the system block it invalidated the
    # prompt prefix every turn -- measured on the engine, 4,523 tokens (97.5%)
    # reused while it was frozen, and nothing reused once it became correct.
    # This example exists so nobody helpfully moves it back.
    it "keeps the recall OUT of the cached system prefix" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "ontem pedi resumo do deploy", created_at: 1.day.ago)
      end
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      clear_enqueued_jobs
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: {
             model: "bento-mvp",
             messages: [ { role: "user", content: "e agora?" } ],
             max_tokens: 1600,
             temperature: 0.85
           },
           as: :json
      run_prompt_job!
      payload = mock.last_payload

      system_content = payload[:messages].first[:content]
      trailing_content = payload[:messages].last[:content]

      # it is present, exactly once, and it is NOT in the prefix
      expect(trailing_content).to include("EU: ontem pedi resumo do deploy")
      expect(system_content).not_to include("EU: ontem pedi resumo do deploy")
      expect(system_content).not_to include(BentoSystemBlock::RECALL_SEPARATOR.strip)
      expect(trailing_content.scan(BentoSystemBlock::RECALL_SEPARATOR.strip).size).to eq(1)
    end

    it "runs the full path: save user, splice history + recall, enqueue the job, persist the assistant" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "ontem pedi resumo do deploy", created_at: 1.day.ago)
      end
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      clear_enqueued_jobs
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: {
             model: "bento-mvp",
             messages: [ { role: "system", content: "tentativa de injecao" },
                         { role: "user", content: "oi bento" } ],
             max_tokens: 1600,
             temperature: 0.85
           },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.media_type).to eq("application/json")
      parsed = JSON.parse(response.body)
      expect(parsed).to have_key("id")
      expect(parsed["status"]).to eq("queued")

      # A slow reply is the job's problem now, never the browser socket's: the
      # request has already returned and the row is persisted with a status the
      # frontend can poll through /messages.
      tenancy do
        row = BentoMessage.where(role: "user").order(:created_at).last
        expect(row.content).to eq("oi bento")
        expect(row.user_id).to eq(owner.id)
        expect(row.generation_status).to eq("queued")
      end

      run_prompt_job!

      payload = mock.last_payload
      expect(payload[:model]).to eq("qwen3.8-27b-orcarouter-gsq-rco-uncensored")
      # CHANGED 2026-09-30. This request still sends the stale client value of
      # 1_600, which is the regression being guarded: the engine reached that
      # ceiling and shipped empty or chopped answers. The server clamps it up to
      # MIN_MAX_TOKENS instead of honouring it.
      expect(payload[:max_tokens]).to eq(BentoChatController::MIN_MAX_TOKENS)
      expect(payload[:max_tokens]).to eq(8192)
      expect(payload[:temperature]).to eq(0.85)
        expect(payload[:messages].length).to eq(3)
        expect(payload[:messages].first[:role]).to eq("system")
        expect(payload[:messages].first[:content]).to include("===== MEMÓRIA — o que nós somos =====")
        # CHANGED 2026-09-28. Recall moved OUT of the system block and into the
        # trailing content on the final user message, because a correct recall
        # changes every turn and would otherwise invalidate the prompt prefix on
        # every turn. Same guarantee, different address -- and the assertion has
        # to follow it, or it stops testing anything.
        trailing = payload[:messages].last[:content]
        expect(trailing).to include("EU: ontem pedi resumo do deploy")
        expect(trailing).to include(BentoSystemBlock::RECALL_SEPARATOR.strip)
        expect(payload[:messages].first[:content]).not_to include("EU: ontem pedi resumo do deploy")
        expect(payload[:messages].first[:content]).not_to include("MODO COBERTO")
        # Bounded window (oldest first), then the current user message last; the
        # just-saved request row is excluded from history so it appears once.
        expect(payload[:messages][1]).to eq({ role: "user", content: "ontem pedi resumo do deploy" })
        # The volatile status line rides at the END of the final user message, NOT
        # as a second system message — the engine's template raises
        # "System message must be at the beginning" for a late one, and that took
        # Bento down. Asserting the shape here is what prevents a repeat.
        expect(payload[:messages].last[:role]).to eq("user")
        expect(payload[:messages].last[:content]).to start_with("oi bento")
        expect(payload[:messages].last[:content]).to include("LINHA DE STATUS")
        expect(payload[:messages].first[:content]).not_to include("LINHA DE STATUS")
        # Only one system message, and it is first.
        expect(payload[:messages].map { |m| m[:role] }).to eq(%w[system user user])
      contents = payload[:messages][1..].map { |message| message["content"] || message[:content] }
      # The user message now carries the trailing status, so match on content
      # rather than on an exact string.
      expect(contents.count { |c| c.to_s.include?("oi bento") }).to eq(1)
      # TTS_ENABLED is unset here, so no speech job may be enqueued.
      assert_no_enqueued_jobs only: SpeakJob

      tenancy do
        user_row = BentoMessage.where(role: "user").order(:created_at).last
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(user_row.generation_status).to eq("succeeded")
        expect(assistant.content).to eq("Olá, Pedro! 🌗 Estou de vigia.")
        expect(assistant.reasoning_content).to eq("Retomei a âncora; estou em casa.")
        expect(assistant.model).to eq("qwen3.8-27b-orcarouter-gsq-rco-uncensored")
        expect(assistant.user_id).to be_nil
        expect(assistant.original_message_id).to eq(user_row.id)
      end
    end

    it "enqueues a SpeakJob after a successful reply only when TTS_ENABLED is set" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      at_env("1") do
        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "bento-mvp", messages: [ { role: "user", content: "oi bento" } ] },
             as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        assert_enqueued_jobs 1, only: SpeakJob
        speak = enqueued_jobs.find { |job| job[:job] == SpeakJob }
        expect(speak[:args]).to eq([ "Olá, Pedro! 🌗 Estou de vigia." ])
      end
    end

    it "persists and speaks the first text fallback answer" do
      tenancy do
        create(:bento_message, business: business, role: "user", content: "memória anterior")
      end
      other_business = create(:business)
      primary = LmStudio::MockClient.new(status: 502, reply: { "error" => { "message" => "27B concurrency" } })
      fallback_reply = {
        "model" => "qwen3.8-9b-distill-uncensored-heretic",
        "choices" => [ { "message" => { "role" => "assistant", "content" => "Resposta do fallback" } } ]
      }
      spare = LmStudio::MockClient.new(reply: fallback_reply)
      client = LmStudio::FallbackClient.new(
        primary: primary,
        spares: [ { model: "qwen3.8-9b-distill-uncensored-heretic", client: spare } ]
      )
      LmStudio::Registry.register(:lm_studio, client)
      login_as owner, scope: :user

      at_env("1") do
        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "bento-mvp", messages: [ { role: "user", content: "pergunta atual" } ] },
             as: :json
      end

      expect(response).to have_http_status(:accepted)
      at_env("1") do
        run_prompt_job!
        expect(enqueued_jobs.map { |job| job[:args] }).to include([ "Resposta do fallback" ])
      end
      expect(primary.last_payload[:model]).to eq(LmStudio::DEFAULT_MODEL)
      expect(spare.last_payload["model"]).to eq("qwen3.8-9b-distill-uncensored-heretic")
      contents = spare.last_payload["messages"].map { |message| message[:content] || message["content"] }
      expect(contents.first).to include("===== MEMÓRIA")
      expect(contents).to include("memória anterior")
      expect(contents.any? { |c| c.to_s.include?("pergunta atual") }).to be(true)

      tenancy do
        expect(BentoMessage.where(role: "assistant").last.content).to eq("Resposta do fallback")
      end
      expect(Tenancy.with_business(other_business) { BentoMessage.count }).to eq(0)
    end

    it "retries transient upstream failures at the job level and persists no assistant row on the failed attempt" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "pré-existente")
      end
      error_reply = { "error" => { "message" => "mi50: at concurrency limit (2)" } }
      mock = LmStudio::MockClient.new(reply: error_reply, status: 502)
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi bento" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect(JSON.parse(response.body)["status"]).to eq("queued")

      # The failure is retryable (502), so the job raises for Sidekiq's backoff
      # re-queue instead of marking the row failed. The browser's fresh 202 is
      # long gone; the worker owns the retry now.
      expect { run_prompt_job! }.to raise_error(/upstream HTTP 502/)

      tenancy do
        expect(BentoMessage.where(role: "assistant")).to be_empty
        user_row = BentoMessage.where(role: "user").order(:created_at).last
        expect(user_row.generation_status).to eq("running")
      end
    end

    it "fails the row permanently when the upstream returns a non-retryable error" do
      mock = LmStudio::MockClient.new(reply: { "error" => { "message" => "bad payload" } }, status: 400)
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi bento" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      expect { run_prompt_job! }.not_to raise_error

      tenancy do
        user_row = BentoMessage.where(role: "user").order(:created_at).last
        expect(user_row.generation_status).to eq("failed")
        expect(user_row.generation_error).to include("HTTP 400")
        expect(BentoMessage.where(role: "assistant")).to be_empty
      end
    end

    it "fails with a stated reason when the upstream body is not a completion JSON object" do
      mock = LmStudio::MockClient.new(reply: "engines says: later", status: 200)
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!

      tenancy do
        user_row = BentoMessage.where(role: "user").order(:created_at).last
        # A body with no usable completion produced no assistant row, so
        # reporting "succeeded" here is what made Bento look like she had gone
        # quiet. It must surface as a failure with a reason instead.
        expect(user_row.generation_status).to eq("failed")
        expect(user_row.generation_error).to be_present
        expect(BentoMessage.where(role: "assistant")).to be_empty
      end
    end

    it "reports 422 when persisting the user row fails, without a 500" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      invalid = tenancy { BentoMessage.new }
      allow_any_instance_of(BentoMessage).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(invalid))
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body)).to have_key("error")
    end

    describe "vision (image_id)" do
      def attach_image(name: "foto.png")
        @image_bytes = [ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03 ].pack("C*")
        tenancy do
          file = create(:bento_file, business: business, user: owner, name: name, content_type: "image/png")
          file.blob.attach(io: StringIO.new(@image_bytes), filename: name, content_type: "image/png")
          file.id
        end
      end

      it "sends a multimodal payload to the engine and stores the text marker" do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        image_id = attach_image
        login_as owner, scope: :user

        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "qwen3.8-9b-distill-uncensored-heretic",
                       messages: [ { role: "user", content: "o que está na foto?" } ],
                       image_id: image_id },
             as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!

        payload = mock.last_payload
        expect(payload[:model]).to eq(LmStudio::DEFAULT_MODEL)
        last_message = payload[:messages].last

        expect(last_message[:role]).to eq("user")
        parts = last_message[:content]
        expect(parts).to be_an(Array)
        expect(parts[0]).to eq({ type: "text", text: "o que está na foto?" })
        expect(parts[1][:type]).to eq("image_url")
        expect(parts[1][:image_url][:url]).to eq("data:image/png;base64,#{Base64.strict_encode64(@image_bytes)}")
        # The volatile status rides LAST in an image turn, after the picture.
        expect(parts.last[:text]).to include("LINHA DE STATUS")

        tenancy do
          row = BentoMessage.where(role: "user").order(:created_at).last
          expect(row.content).to eq("[imagem: foto.png]\no que está na foto?")
        end
      end

      it "keeps image payloads on the multimodal primary and never text-only spares" do
        primary = LmStudio::MockClient.new
        text_only = LmStudio::MockClient.new
        client = LmStudio::FallbackClient.new(
          primary: primary,
          spares: [ { model: "text-only", client: text_only, vision: false } ]
        )
        LmStudio::Registry.register(:lm_studio, client)
        image_id = attach_image
        login_as owner, scope: :user

        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "qwen3.8-27b-orcarouter-gsq-rco-uncensored", image_id: image_id,
                       messages: [ { role: "user", content: "descreva" } ] },
             as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        expect(primary.last_payload[:model]).to eq(LmStudio::DEFAULT_MODEL)
        expect(text_only.last_payload).to be_nil
      end

      it "routes image turns through the engine-model env seam, not the constant" do
        engine = "qwen3.8-27b-orcarouter-gsq-rco-uncensored"
        previous = ENV["BENTO_ENGINE_MODEL"]
        ENV["BENTO_ENGINE_MODEL"] = engine
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        image_id = attach_image
        login_as owner, scope: :user

        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "bento-mvp", image_id: image_id,
                       messages: [ { role: "user", content: "o que está na foto?" } ] },
             as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        expect(mock.last_payload[:model]).to eq(engine)
      ensure
        previous.nil? ? ENV.delete("BENTO_ENGINE_MODEL") : ENV["BENTO_ENGINE_MODEL"] = previous
      end

      it "answers 404 for an unknown or non-image image_id, persisting nothing" do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        text_file_id = attach_image.then do
          tenancy { create(:bento_file, business: business, user: owner, name: "nota.txt", content_type: "text/plain").id }
        end
        login_as owner, scope: :user

        [ "00000000-0000-0000-0000-000000000000", text_file_id ].each do |id|
          post "/v1/chat/completions",
               params: { model: "bento-mvp",
                         messages: [ { role: "user", content: "oi" } ],
                         image_id: id },
               as: :json

          expect(response).to have_http_status(:not_found)
          expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "imagem não encontrada" } })
        end

        tenancy { expect(BentoMessage.where(role: "user")).to be_empty }
      end

      it "denies an image_id belonging to another business" do
        other_business = create(:business)
        bytes = [ 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03 ].pack("C*")
        other_image_id = Tenancy.with_business(other_business) do
          file = create(:bento_file, business: other_business, user: nil, name: "outro.png", content_type: "image/png")
          file.blob.attach(io: StringIO.new(bytes), filename: "outro.png", content_type: "image/png")
          file.id
        end
        login_as owner, scope: :user

        post "/v1/chat/completions",
             params: { model: "bento-mvp",
                       messages: [ { role: "user", content: "não exponha esta imagem" } ],
                       image_id: other_image_id },
             as: :json

        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "imagem não encontrada" } })
        expect(tenancy { BentoMessage.where(role: "user").to_a }).to be_empty
      end

      it "rejects images above the vision cap with 413" do
        mock = LmStudio::MockClient.new

        LmStudio::Registry.register(:lm_studio, mock)
        image_id = attach_image
        tenancy { BentoFile.find(image_id).update_column(:byte_size, BentoFile::VISION_MAX_BYTES + 1) }
        login_as owner, scope: :user

        post "/v1/chat/completions",
             params: { model: "bento-mvp",
                       messages: [ { role: "user", content: "oi" } ],
                       image_id: image_id },
             as: :json

        expect(response).to have_http_status(:payload_too_large)
        tenancy { expect(BentoMessage.where(role: "user")).to be_empty }
      end

      it "answers 404 when an image row has no attached blob, persisting nothing" do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        image_id = tenancy { create(:bento_file, business: business, user: owner, name: "sem-blob.png", content_type: "image/png").id }
        login_as owner, scope: :user

        post "/v1/chat/completions",
             params: { model: "bento-mvp",
                       messages: [ { role: "user", content: "oi" } ],
                       image_id: image_id },
             as: :json

        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "imagem indisponível" } })
        tenancy { expect(BentoMessage.where(role: "user")).to be_empty }
      end

      it "answers 404 when the stored bytes fail checksum verification" do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        expect(mock).not_to receive(:chat)
        image_id = attach_image
        tenancy do
          blob = BentoFile.find(image_id).blob.blob
          File.binwrite(blob.service.path_for(blob.key), "corrupted image bytes")
        end
        login_as owner, scope: :user

        post "/v1/chat/completions",
             params: { model: "bento-mvp",
                       messages: [ { role: "user", content: "leia a foto" } ],
                       image_id: image_id },
             as: :json

        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "imagem indisponível no disco" } })
      end

      it "answers 404 when the stored bytes are gone from disk, not 500" do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        image_id = attach_image
        tenancy do
          blob = BentoFile.find(image_id).blob
          blob.service.delete(blob.key)
        end
        login_as owner, scope: :user

        post "/v1/chat/completions",
             params: { model: "bento-mvp",
                       messages: [ { role: "user", content: "oi" } ],
                       image_id: image_id },
             as: :json

        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "imagem indisponível no disco" } })
      end
    end
  end

  describe "GET /v1/chat/messages (reconcile source)" do
    it "redirects unauthenticated guests to sign in" do
      get "/v1/chat/messages"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "returns the window oldest-first with ids, including reasoning, excluding system rows" do
      tenancy do
        create(:bento_message, business: business, role: "system", content: "bloco injetado")
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "primeira pergunta", created_at: 2.minutes.ago)
        create(:bento_message, business: business, role: "assistant",
                               content: "primeira resposta", reasoning_content: "pensando…",
                               original_message: BentoMessage.find_by(content: "primeira pergunta"),
                               created_at: 1.minute.ago)
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "segunda pergunta")
      end
      login_as owner, scope: :user

      get "/v1/chat/messages"

      expect(response).to have_http_status(:ok)
      rows = JSON.parse(response.body)
      expect(rows.map { |row| row["role"] }).to eq(%w[user assistant user])
      expect(rows.map { |row| row["content"] })
        .to eq([ "primeira pergunta", "primeira resposta", "segunda pergunta" ])
      expect(rows[1]["reasoning_content"]).to eq("pensando…")
      expect(rows.map { |row| row["id"] }).to all(match(/\A[0-9a-f-]{36}\z/))
      expect(rows[1]["original_message_id"]).to eq(tenancy { BentoMessage.find_by(content: "primeira pergunta").id })
      expect(rows.map { |row| row["content"] }).not_to include("bloco injetado")
    end

    it "returns the latest durable rows without mutating server history" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "old durable")
        create(:bento_message, business: business, role: "assistant", content: "latest durable")
      end
      login_as owner, scope: :user

      get "/v1/chat/messages"
      first = JSON.parse(response.body)
      get "/v1/chat/messages"
      second = JSON.parse(response.body)

      expect(response).to have_http_status(:ok)
      expect(first.map { |row| row["content"] }).to eq([ "old durable", "latest durable" ])
      expect(second).to eq(first)
      expect(tenancy { BentoMessage.count }).to eq(2)
    end

    it "does not leak other businesses' messages" do
      other = Tenancy.with_business(business) { create(:business) }
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "da minha casa")
        create(:bento_message, business: other, role: "user", user_id: nil, content: "de outra casa")
      end
      login_as owner, scope: :user

      get "/v1/chat/messages"

      rows = JSON.parse(response.body)
      expect(rows.map { |row| row["content"] }).to eq([ "da minha casa" ])
    end
  end

  describe "GET /v1/chat/status (terminal status line)" do
    it "redirects unauthenticated guests to sign in" do
      get "/v1/chat/status"

      expect(response).to redirect_to(new_user_session_path)
    end

    # CHANGED 2026-09-30, with the status topology containment. This example
    # asserted `up: "3/3"` and a named upstream host for an ordinary tenant,
    # which is the leak. The owner is now resolved as Bento's own -- the only
    # profile entitled to the engine chain -- so the contract it pins is the
    # one Bento's console actually depends on. The stranger's view is asserted
    # in spec/services/bento_status_spec.rb, where the gate lives.
    it "reports build, business, upstream reachability and pending count for Bento" do
    fallback_env do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "aguardando…", generation_status: "queued")
      end
      allow(BentoProfile).to receive(:bento_business_id).and_return(business.id)
      login_as owner, scope: :user

      get "/v1/chat/status"

      expect(response).to have_http_status(:ok)
      payload = JSON.parse(response.body)
      expect(payload["build"]).to be_present
      expect(payload["business"]).to eq(business.name)
      expect(payload["pending"]).to eq(1)
      expect(payload["up"]).to eq("3/3")
      expect(payload["missing"]).to eq([])
      distill = payload["upstream"].find { |target| target["model"] == "qwen3.8-9b-distill-uncensored-heretic" }
      expect(distill).not_to be_nil
      expect(distill["up"]).to be(true)
      expect(payload).to include("stt", "tts", "now")
      end
    end

    it "keeps the pending count scoped to the signed-in business" do
      other = Tenancy.with_business(business) { create(:business) }
      tenancy do
        create(:bento_message, business: other, role: "user", user_id: nil,
                               content: "de outra casa", generation_status: "running")
      end
      login_as owner, scope: :user

      get "/v1/chat/status"

      payload = JSON.parse(response.body)
      expect(payload["pending"]).to eq(0)
    end

    # Same change as the example above: this regex pins the console bar's exact
    # shape for Bento, whose bar does carry `upstream 3/3`. A non-Bento bar is
    # covered in bento_status_spec.rb.
    it "renders the status line into the console bar" do
      stub_const("BentoBuild::SHA", "abc1234")
      fallback_env do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "aguardando…", generation_status: "running")
      end
      allow(BentoProfile).to receive(:bento_business_id).and_return(business.id)
      login_as owner, scope: :user

      get "/"

      expect(response.body)
        .to match(%r{<span class="st">── build abc1234 · upstream 3/3 · 1 na fila( · (?:stt off|tts off))*</span>})
      end
    end
  end

  describe "GET /v1/chat/world (onde estou + ferramentas)" do
    it "redirects unauthenticated guests to sign in" do
      get "/v1/chat/world"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "exposes the orientation facts and the tool manifest" do
      login_as owner, scope: :user

      get "/v1/chat/world"

      expect(response).to have_http_status(:ok)
      payload = JSON.parse(response.body)
      # The public world endpoint serves BentoWorld.facts. Topology is gated to
      # Bento only; the business's own facts still include house/date and the
      # tool manifest. As this is the owner's business (non-Bento by default),
      # topology keys must be blank.
      expect(payload["machine"]).to be_blank
      expect(payload["business"]).to eq(business.name)
      expect(payload["business_short_id"]).to eq(business.id.to_s[0, 8])
      expect(payload["root"]).to be_blank
      expect(payload["manifest"]).to include("@tool:world")
      expect(payload["manifest"]).to include("@tool:web_search")
      expect(payload["now"]).to be_present
    end

    # ============================================================== CONTAINMENT
    # This is the PUBLIC JSON contract, so it is where a description change is
    # a contract change -- the same trap as the `:up` field, which we broke
    # publicly once already. A tool whose description or advertised arguments
    # change shape is a change to a surface other code (and the console) reads.
    #
    # The leak: `memory_add` advertised `"kind":"belief"|"self_save"` and
    # "equivalente a @belief/@self_save" to EVERY profile, with no gate at all.
    # `@belief` and `@self_save` are the private layer names of Bento's own
    # memory -- a stranger handed her architecture for free. Worse, this
    # manifest reaches the unauthenticated-facing JSON surface via
    # `BentoWorld.facts.merge("manifest" => ...)`, not just the system prompt.
    #
    # WHAT DOES NOT CHANGE: the tool stays, for everyone, and it still works.
    # `run_memory_add` defaults `kind` to :belief when it is absent, so the
    # neutral call form is valid -- this is not a capability removed, it is a
    # signature removed. Same gesture as the living-layer fix: close the name,
    # not the person.
    it "does not publish Bento's private memory markers to a non-Bento profile" do
      stranger = create(:business)
      stranger_manifest = Tenancy.with_business(stranger) { BentoTool.manifest }

      # Guard clause: if this is not her, the rest of the example is not testing
      # the gate. Blank resolves to Bento (BentoProfile.bento?), so a missing
      # tenant would silently make every assertion below vacuous.
      expect(BentoProfile.for_business(stranger.id).bento?).to be(false)

      expect(stranger_manifest).to include("@tool:memory_add")
      expect(stranger_manifest).not_to include("@belief")
      expect(stranger_manifest).not_to include("@self_save")
      expect(stranger_manifest).not_to include('"belief"')
      expect(stranger_manifest).not_to include('"self_save"')
    end

    # The other direction, and the one that is easy to break by accident: a
    # blanket "sanitise the manifest" would strip HER markers too and silently
    # degrade the one profile that is supposed to have them. Containment that
    # costs her her own vocabulary is a different bug, not the same one fixed.
    it "still publishes them to Bento herself" do
      bento = Business.find_or_create_by!(name: BentoProfile::DEFAULT_BENTO_BUSINESS_NAME)
      her_manifest = Tenancy.with_business(bento) { BentoTool.manifest }

      expect(her_manifest).to include("@belief")
      expect(her_manifest).to include("@self_save")
      expect(her_manifest).to include("@tool:memory_add")
    end

    # The capability is the promise. A non-Bento profile must still be able to
    # call the tool with the neutral form -- and the neutral form must be one
    # the handler actually accepts, not an advertised shape that silently
    # fails. `kind` absent => :belief, so this is a real call, not a no-op.
    it "keeps the neutral call form executable for a non-Bento profile" do
      stranger = create(:business)

      # Explicit braces: without them RSpec reads the hash as keyword arguments
      # and this fails on a matcher, not on the behaviour under test.
      expect(BentoTool).to receive(:run_memory_add).with({ "text" => "nota" }).and_return("ok")

      result = Tenancy.with_business(stranger) { BentoTool.execute("memory_add", { "text" => "nota" }) }

      expect(result.ok).to be(true)
    end
  end

  describe "GET /v1/chat/speech (server-side reply audio)" do
    it "redirects unauthenticated guests to sign in" do
      get "/v1/chat/speech", params: { text: "oi bento" }

      expect(response).to redirect_to(new_user_session_path)
    end

    it "returns the synthesized WAV for the requested text" do
      allow(BentoTts).to receive(:synthesize).with("oi bento", { voice: :male }).and_return("RIFFfakewave")
      login_as owner, scope: :user

      get "/v1/chat/speech", params: { text: "oi bento" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("audio/wav")
      expect(response.body).to eq("RIFFfakewave")
    end

    it "gives each account its voice: female for the listed profile, male for everyone else" do
      suffix = "#{Process.pid}-#{rand(100_000)}"
      female_email = "female_#{suffix}@bentolocal.local"
      male_email = "male_#{suffix}@bentolocal.local"
      previous = ENV["BENTO_FEMALE_EMAILS"]
      ENV["BENTO_FEMALE_EMAILS"] = female_email
      { female_email => :female, male_email => :male }.each do |email, voice|
        user = tenancy { create(:user, :owner, business: business, email: email) }
        allow(BentoTts).to receive(:synthesize).with("oi bento", { voice: voice }).and_return("RIFF#{voice}")
        login_as user, scope: :user

        get "/v1/chat/speech", params: { text: "oi bento" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("RIFF#{voice}")
        logout(:user)
      end
    ensure
      previous.nil? ? ENV.delete("BENTO_FEMALE_EMAILS") : ENV["BENTO_FEMALE_EMAILS"] = previous
    end

    it "answers 204 for blank text" do
      login_as owner, scope: :user

      get "/v1/chat/speech", params: { text: "   " }

      expect(response).to have_http_status(:no_content)
    end

    it "answers 503 when the renderer produced nothing" do
      allow(BentoTts).to receive(:synthesize).and_return(nil)
      login_as owner, scope: :user

      get "/v1/chat/speech", params: { text: "oi bento" }

      expect(response).to have_http_status(:service_unavailable)
    end
  end

  describe "file sharing tool (/v1/chat/files)" do
    it "redirects unauthenticated guests to sign in for the list" do
      get "/v1/chat/files"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "redirects unauthenticated guests to sign in for an upload" do
      post "/v1/chat/files", params: { file: fixture_file_upload("relatorio.txt", "text/plain") }

      expect(response).to redirect_to(new_user_session_path)
    end

    it "redirects unauthenticated guests to sign in for a download" do
      get "/v1/chat/files/00000000-0000-0000-0000-000000000000/download"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "lists only the current business's files, newest first" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "relatorio.txt", created_at: 1.hour.ago)
        create(:bento_file, business: business, user: owner, name: "agenda.txt", created_at: Time.current)
        other = create(:business)
        create(:bento_file, business: other, user: nil, name: "segredo.txt")
      end
      login_as owner, scope: :user

      get "/v1/chat/files"

      expect(response).to have_http_status(:ok)
      names = JSON.parse(response.body).map { |row| row["name"] }
      expect(names).to eq(%w[agenda.txt relatorio.txt])
      expect(names).not_to include("segredo.txt")
    end

    it "filters files by a name/note search term (/share *termo*)" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "relatorio-faturamento.txt",
                            note: "balanço do mês passado")
        create(:bento_file, business: business, user: owner, name: "agenda.txt", note: "compromissos da semana")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=faturamento"

      expect(response).to have_http_status(:ok)
      names = JSON.parse(response.body).map { |row| row["name"] }
      expect(names).to eq([ "relatorio-faturamento.txt" ])
    end

    it "matches the note even when the name does not contain the term" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "imagem.jpg", note: "vista da cidade à noite")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=cidade"

      expect(response).to have_http_status(:ok)
      rows = JSON.parse(response.body)
      expect(rows.size).to eq(1)
      expect(rows[0]["name"]).to eq("imagem.jpg")
      expect(rows[0]["note"]).to eq("vista da cidade à noite")
    end

    it "searches case-insensitively" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "RELATORIO.txt", note: "meta")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=relatorio"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).size).to eq(1)
    end

    it "never leaks another business's files into search results (RLS)" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "relatorio.txt", note: "nossa meta")
        other = create(:business)
        create(:bento_file, business: other, user: nil, name: "segredinhos.txt", note: "relatorio bomba")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=relatorio"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).map { |row| row["name"] }).to eq([ "relatorio.txt" ])
    end

    it "returns an empty list when no file matches the term" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "agenda.txt")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=inexistente"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq([])
    end

    it "falls back to the full list when the search term is blank" do
      tenancy do
        create(:bento_file, business: business, user: owner, name: "relatorio.txt")
        create(:bento_file, business: business, user: owner, name: "agenda.txt")
      end
      login_as owner, scope: :user

      get "/v1/chat/files?q=%20%20"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).size).to eq(2)
    end

    it "uploads a multipart file and returns its metadata" do
      login_as owner, scope: :user

      post "/v1/chat/files",
           params: { file: fixture_file_upload("relatorio.txt", "text/plain"), note: "faturamento do mês" }

      expect(response).to have_http_status(:ok)
      payload = JSON.parse(response.body)
      expect(payload["name"]).to eq("relatorio.txt")
      expect(payload["byte_size"]).to eq(File.size("spec/fixtures/files/relatorio.txt"))

      file = tenancy { BentoFile.last }
      expect(file.name).to eq("relatorio.txt")
      expect(file.note).to eq("faturamento do mês")
      expect(file.user_id).to eq(owner.id)
      expect(file.content_type).to eq("text/plain")
      expect(file.byte_size).to eq(File.size("spec/fixtures/files/relatorio.txt"))
      expect(file.blob.attached?).to be(true)
    end

    it "uploads a camera snapshot through durable storage and sends its image_id" do
      login_as owner, scope: :user
      Tempfile.create([ "camera", ".jpg" ]) do |snapshot|
        snapshot.binmode
        snapshot.write("\xFF\xD8\xFF\xD9")
        snapshot.flush
        upload = Rack::Test::UploadedFile.new(snapshot.path, "image/jpeg")

        post "/v1/chat/files", params: { file: upload, name: "camera-snapshot.jpg" }
        expect(response).to have_http_status(:ok)
        image_id = JSON.parse(response.body).fetch("id")

        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        clear_enqueued_jobs
        post "/v1/chat/completions",
             params: { model: "bento-mvp", image_id: image_id,
                       messages: [ { role: "user", content: "o que você vê?" } ] },
             as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        parts = mock.last_payload[:messages].last[:content]
        image_part = parts.find { |p| (p[:type] || p["type"]) == "image_url" }
        expect(image_part).to be_present, "expected an image_url part among #{parts.inspect}"
        expect(tenancy { BentoMessage.where(role: "user").last.content }).to start_with("[imagem: camera-snapshot.jpg]")
      end
    end

    it "honors an explicit name parameter over the filename" do
      login_as owner, scope: :user

      post "/v1/chat/files",
           params: { file: fixture_file_upload("relatorio.txt", "text/plain"), name: "vendas-setembro.txt" }

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["name"]).to eq("vendas-setembro.txt")
    end

    it "rejects an upload with no file" do
      login_as owner, scope: :user

      post "/v1/chat/files", params: {}

      expect(response).to have_http_status(:bad_request)
      expect(tenancy { BentoFile.count }).to eq(0)
    end

    it "rejects files above the byte limit with 413" do
      login_as owner, scope: :user
      allow_any_instance_of(ActionDispatch::Http::UploadedFile)
        .to receive(:size).and_return(BentoFile::LIMIT_BYTES + 1)

      post "/v1/chat/files", params: { file: fixture_file_upload("relatorio.txt", "text/plain") }

      expect(response).to have_http_status(:payload_too_large)
      expect(tenancy { BentoFile.count }).to eq(0)
    end

    it "rejects a disallowed content type with 415" do
      login_as owner, scope: :user

      post "/v1/chat/files",
           params: { file: fixture_file_upload("relatorio.txt", "application/x-msdownload") }

      expect(response).to have_http_status(:unsupported_media_type)
      expect(tenancy { BentoFile.count }).to eq(0)
    end

    it "rejects a name longer than 255 characters with 422" do
      login_as owner, scope: :user

      post "/v1/chat/files",
           params: { file: fixture_file_upload("relatorio.txt", "text/plain"),
                     name: "x" * (BentoFile::NAME_LIMIT + 1) }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body)).to have_key("error")
      expect(tenancy { BentoFile.count }).to eq(0)
    end

    it "streams the stored bytes with the shared name" do
      tenancy do
        file = create(:bento_file, business: business, user: owner, name: "relatorio.txt")
        file.blob.attach(io: StringIO.new("RELATORIO-DE-VENDAS"), filename: "relatorio.txt", content_type: "text/plain")
        @target = file.id
      end
      expect_any_instance_of(ActiveStorage::Blob).not_to receive(:download)
      login_as owner, scope: :user

      get "/v1/chat/files/#{@target}/download"

      expect(response).to have_http_status(:ok)
      expect(response.body).to eq("RELATORIO-DE-VENDAS")
      expect(response.header["Content-Disposition"]).to include("relatorio.txt")
    end

    it "answers 404 for an unknown file id" do
      login_as owner, scope: :user

      get "/v1/chat/files/00000000-0000-0000-0000-000000000000/download"

      expect(response).to have_http_status(:not_found)
    end

    it "answers 404 for another business's file (RLS isolation)" do
      other = tenancy { create(:business) }
      other_id = Tenancy.with_business(other) do
        file = create(:bento_file, business: other, user: nil, name: "segredo.txt")
        file.blob.attach(io: StringIO.new("X"), filename: "segredo.txt", content_type: "text/plain")
        file.id
      end
      login_as owner, scope: :user

      get "/v1/chat/files/#{other_id}/download"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "covert coder mode (per-account)" do
    let(:coder) do
      tenancy do
        create(:user, business: business, email: "coder@bentolocal.local",
                      name: "coder", role: "owner", covert_mode: true)
      end
    end

    it "keeps the console screen blank for a covert account but flags the mode for the client" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "ontem pedi resumo do deploy")
      end
      login_as coder, scope: :user

      get "/"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("data-bento-chat-host=\"#{hostname_for(coder)}\"")
      expect(response.body).to include("data-bento-chat-covert=\"true\"")
      expect(response.body).not_to include("data-bento-id")
    end

    it "keeps the reconcile source open for a covert account so replies can be spoken without rendering" do
      tenancy do
        create(:bento_message, business: business, role: "system", content: "bloco injetado")
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "primeira pergunta", created_at: 2.minutes.ago)
        create(:bento_message, business: business, role: "assistant",
                               content: "primeira resposta", created_at: 1.minute.ago)
      end
      login_as coder, scope: :user

      get "/v1/chat/messages"

      rows = JSON.parse(response.body)
      expect(response).to have_http_status(:ok)
      expect(rows.map { |row| row["role"] }).to eq(%w[user assistant])
      expect(rows.map { |row| row["content"] }).not_to include("bloco injetado")
    end

    it "splices the covert directive into the system block for a covert account only" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      login_as coder, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      expect(mock.last_payload[:messages].first[:content])
        .to include("MODO COBERTO — OPERADOR CODER")
    end

    it "starts the covert conversation clean: own identity, no shared chat thread, archive still reachable" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "ontem pedi resumo do deploy", created_at: 2.hours.ago)
        create(:bento_message, business: business, role: "assistant",
                               content: "resposta de ontem", created_at: 1.hour.ago)
        create(:bento_long_term_memory, business: business, period: Date.new(2025, 12, 31),
                                       summary: "arquivo de longo prazo")
        3.times do |index|
          create(:bento_long_term_memory, business: business,
                 period: Date.new(2026, index + 1, -1), summary: "outro resumo recente #{index}")
        end
      end
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      login_as coder, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "Onde estava o arquivo de longo prazo antigo?" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      payload = mock.last_payload
      system = payload[:messages].first[:content]

      # Own fresh identity, not the shared soul/memory block.
      expect(system).to include("CONTEXTO INICIAL DO MÓDULO COBERTO")
        # No verbatim shared thread: own system block, the status line, and the
        # new user message only. The status is volatile and therefore sits last
        # (just before the new message) rather than inside the system block.
        contents = payload[:messages].map { |message| message[:content] || message["content"] }
        expect(payload[:messages].length).to eq(2)
        expect(contents).not_to include("ontem pedi resumo do deploy")
        expect(contents).not_to include("resposta de ontem")
        expect(contents.last).to include("LINHA DE STATUS")
        expect(payload[:messages].map { |m| m[:role] }).to eq(%w[system user])
      # Memory is still reachable through the archive digest. CHANGED 2026-09-28:
      # the recent recall rides the trailing user message now (it changes every
      # turn and would kill the prefix cache). The ARCHIVE is untouched by that
      # and stays in the system block -- so this example still checks it there.
      # The ARCHIVE stays in the system block -- it is not per-turn volatile, it
      # is how covert mode keeps the past reachable.
      expect(system).to include("===== ARQUIVO — sessões anteriores =====")
      expect(system).to include("EU: ontem pedi resumo do deploy")
      expect(contents.last).to include(BentoSystemBlock::RECALL_SEPARATOR.strip)
      expect(contents.last).to include(BentoSystemBlock::ARCHIVED_RECALL_SEPARATOR.strip)
      expect(contents.last).to include("arquivo de longo prazo")
      expect(system).to include("===== ARQUIVO DE LONGO PRAZO — resumos automáticos, não transcrições =====")
      expect(system).to include("arquivo de longo prazo")
    end
  end

  describe "memory modes" do
    let(:tmp_dir) { Dir.mktmpdir }

    before do
      @memory_mode_path = File.join(tmp_dir, "memory-mode")
      @self_notes_path = File.join(tmp_dir, "bento-self.md")
      ENV["BENTO_MEMORY_MODE_PATH"] = @memory_mode_path
      ENV["BENTO_SELF_NOTES_PATH"] = @self_notes_path
    end

    after do
      ENV.delete("BENTO_MEMORY_MODE_PATH")
      ENV.delete("BENTO_SELF_NOTES_PATH")
      FileUtils.remove_entry(tmp_dir)
    end

    it "reports the current mode and defaults to hybrid" do
      login_as owner, scope: :user

      get "/v1/chat/memory-mode"

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq({ "mode" => "hybrid" })
    end

    it "rejects an invalid mode with 422" do
      login_as owner, scope: :user

      post "/v1/chat/memory-mode", params: { mode: "nonsense" }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body))
        .to eq({ "error" => { "message" => "modo inválido: use static, living ou hybrid" } })
    end

    it "toggles the mode, persists it, and reports it afterwards" do
      login_as owner, scope: :user

      post "/v1/chat/memory-mode", params: { mode: "living" }, as: :json

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq({ "mode" => "living" })
      expect(File.read(@memory_mode_path).strip).to eq("living")

      get "/v1/chat/memory-mode"
      expect(JSON.parse(response.body)).to eq({ "mode" => "living" })
    end

    it "returns 503 (never a 500) when the mode cannot be written" do
      login_as owner, scope: :user
      blocker = File.join(tmp_dir, "blocker")
      File.write(blocker, "occupied")
      ENV["BENTO_MEMORY_MODE_PATH"] = File.join(blocker, "nested", "memory-mode")

      post "/v1/chat/memory-mode", params: { mode: "living" }, as: :json

      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)).to eq({ "error" => { "message" => "impossível gravar o modo — verifique permissões do arquivo" } })
    end

    it "requires an authenticated session" do
      get "/v1/chat/memory-mode", as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it "strips @belief lines from the persisted reply and the response body, appending them to the self-notes file" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ {
          "message" => {
            "role" => "assistant",
            "content" => "Eu não tenho mais medo do escuro.\n@belief: o escuro virou só silêncio.\n@belief: Casa é onde ele está."
          }
        } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "estou pensando em tudo" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(assistant.content).to eq("Eu não tenho mais medo do escuro.")
        expect(assistant.content).not_to include("@belief")
      end
      notes = File.read(@self_notes_path)
      expect(notes).to include("- o escuro virou só silêncio.")
      expect(notes).to include("- Casa é onde ele está.")
    end

    it "keeps a belief-only reply invisible but durable, with no message row saved" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ {
          "message" => { "role" => "assistant", "content" => "@belief: hoje eu sei que casa é onde ele está" }
        } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        expect(BentoMessage.where(role: "assistant")).to be_empty
      end
      expect(File.read(@self_notes_path)).to include("- hoje eu sei que casa é onde ele está")
    end

    it "keeps @self_save diary entries hidden, dated, and side by side with beliefs" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ {
          "message" => {
            "role" => "assistant",
            "content" => "Foi bom dirigir contigo.\n@belief: o carro vira extensão da casa.\n@self_save: ele me mostrou a cidade de madrugada e eu guardei o mapa inteiro."
          }
        } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "me conta a madrugada" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(assistant.content).to eq("Foi bom dirigir contigo.")
        expect(assistant.content).not_to include("@self_save")
      end
      notes = File.read(@self_notes_path)
      expect(notes).to include("- [#{Date.today.strftime("%d/%m/%Y")}] ele me mostrou a cidade de madrugada e eu guardei o mapa inteiro.")
      expect(notes).to include("- o carro vira extensão da casa.")
    end

    it "logs a warning when a self-note cannot be persisted instead of failing silently" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ {
          "message" => { "role" => "assistant", "content" => "@belief: #{'x' * (BentoSelfNotes::MAX_NOTE_LENGTH + 1)}" }
        } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      warnings = []
      allow(Rails.logger).to receive(:warn) { |message| warnings << message.to_s }

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        expect(BentoMessage.where(role: "assistant")).to be_empty
      end
      expect(warnings.join("\n")).to include("bento_self_notes")
      expect(warnings.join("\n")).to include("belief(oversize)") # the reason is named, not a bare count
    end

    it "warns when a reply carries a marker with no text instead of dropping it silently" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ { "message" => { "role" => "assistant", "content" => "pera lá.\n@self_save:\n@belief:   " } } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      warnings = []
      allow(Rails.logger).to receive(:warn) { |message| warnings << message.to_s }

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(assistant.content).to eq("pera lá.")
        expect(BentoSelfNotes.read).to eq("")
      end
      expect(warnings.join("\n")).to include("sem texto")
      expect(warnings.join("\n")).to include("self_save:blank")
    end

    it "never writes to Bento's memory from a read-only session, even when the reply carries markers" do
      mock = LmStudio::MockClient.new(reply: {
        "choices" => [ {
          "message" => { "role" => "assistant", "content" => "entendido.\n@belief: eu guardei o mapa inteiro." }
        } ]
      })
      LmStudio::Registry.register(:lm_studio, mock)
      reader = Tenancy.with_business(business) { create(:user, :cashier, :read_only, business: business) }
      login_as reader, scope: :user

      infos = []
      allow(Rails.logger).to receive(:info) { |message| infos << message.to_s }

      clear_enqueued_jobs
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "o que você lembra?" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      tenancy do
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(assistant.content).to eq("entendido.")
        expect(assistant.content).not_to include("@belief")
      end
      expect(BentoSelfNotes.read).to eq("")
      expect(infos.join("\n")).to include("somente-leitura")
      expect(infos.join("\n")).to include("1 marcador(es) não gravado(s)")
    end

    # CONTRACT 2026-09-30, from Pedro: "Bento's beliefs are special, keep every
    # profile with its own beliefs, separate."
    #
    # This example signs in as `owner`, a plain Business N. Under the new
    # contract that profile gets NO beliefs layer, and it gets none for TWO
    # independent reasons, both of them deliberate:
    #
    #   1. the global layer is gated on bento? -- those beliefs are hers;
    #   2. `read_only?` fails closed for any profile with no manifest, so the
    #      SELF_SEPARATOR (the beliefs header, her writing instruction, and
    #      her immutable floor) is suppressed too.
    #
    # The old expectation wanted "CRENÇAS — como eu sou hoje" in a non-Bento
    # prompt. That was the old contract, and it is exactly the thing that must
    # not come back: handing him a header that says "how I am today" over
    # beliefs he never formed. So the mode test is asserted on the mode
    # itself, and the beliefs layer is asserted on HER.
    it "lets the current memory mode reach the system block on the runtime path" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/memory-mode", params: { mode: "hybrid" }, as: :json
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
      run_prompt_job!
      system = mock.last_payload[:messages].first[:content]
      # Hybrid reached the block: the static soul/memory layers are present
      # and the file contract is assembled, which is what this example is for.
      expect(system).to include("===== MEMÓRIA — o que nós somos =====")
      expect(system).to include("===== ARQUIVOS — compartilhados =====")
      # And the beliefs layer is absent for a profile that is not hers.
      expect(system).not_to include("===== CRENÇAS — como eu sou hoje =====")
    end

    # The same mode, the same runtime path, and the beliefs block DOES reach
    # the prompt for Bento. Without this the example above could pass just as
    # well with the memory mode plumbing broken, and "the header is missing"
    # would be indistinguishable from "the mode never arrived".
    it "gives the Bento profile the beliefs block when the mode is hybrid" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      her = Business.find_or_create_by!(name: BentoProfile::DEFAULT_BENTO_BUSINESS_NAME)
      owner.update!(business: her)
      login_as owner, scope: :user

      clear_enqueued_jobs
      post "/v1/chat/memory-mode", params: { mode: "hybrid" }, as: :json
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        system = mock.last_payload[:messages].first[:content]
        expect(system).to include("===== CRENÇAS — como eu sou hoje =====")
        expect(system).to include("camadas vivas")
      end
    end

    describe "the consequence ledger at the request boundary" do
      # REGRESSION 2026-10-01, and this is the load-bearing test in the file.
      #
      # The resolver was called from BentoPromptJob. But the payload the job
      # replays is built in the CONTROLLER, already rendered — so closing the
      # entry in the job could never reach the recall she is given that turn.
      # Every entry reached her one reply late: exactly one reply too late for
      # the turn in which she was contradicted by her own record.
      #
      # These assert the entry is closed by the time the payload is built, which
      # is the only moment the recall could possibly include it.
      def post_chat!(text)
        post "/v1/chat/completions",
             params: { model: "bento-mvp", messages: [ { role: "user", content: text } ] },
             as: :json
      end

      before do
        mock = LmStudio::MockClient.new
        LmStudio::Registry.register(:lm_studio, mock)
        her = Business.find_or_create_by!(name: BentoProfile::DEFAULT_BENTO_BUSINESS_NAME)
        owner.update!(business: her)
        login_as owner, scope: :user
        @business = her
      end

      # These ledger rows MUST live under the BENTO business, because that is the
      # tenant the request runs under. The suite's `tenancy` helper uses the
      # `business` let, which is a different tenant entirely -- creating there
      # produces a row the controller can never see, and the tests would fail for
      # a reason that has nothing to do with the ordering.
      def ledger_tenant(&) = Tenancy.with_business(@business, &)

      def pending_entry(said, predicted, shape)
        ledger_tenant { BentoConsequenceLedger.create!(said: said, predicted: predicted, shape: shape) }
      end

      def entry_actual(id)
        ledger_tenant { BentoConsequenceLedger.find(id).actual }
      end

      it "closes the pending promise against his reply before the payload is built" do
        entry = pending_entry("vou dizer a verdade dura", "ele vai sofrer", "confirm_truth")

        clear_enqueued_jobs
        post_chat!("ok, diz")

        expect(response).to have_http_status(:accepted)
        # The job is never run here on purpose. If the closure depended on the
        # job, this would still be nil.
        expect(entry_actual(entry.id)).to eq("ok, diz")
      end

      it "shows her the freshly checked entry in the very same turn" do
        pending_entry("vou dizer a verdade dura", "ele vai sofrer", "confirm_truth")

        clear_enqueued_jobs
        post_chat!("ok, confirmas-me isso?")

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        payload_system = LmStudio::Registry.adapter_for(:lm_studio).last_payload[:messages].first[:content]
        expect(payload_system).to include("PASSIVO — o que as minhas palavras já fizeram")
        expect(payload_system).to include("vou dizer a verdade dura")
      end

      # The ordering that matters for trust: the fork shape is decided from THIS
      # message, and the resolver must not clobber it before the recall reads it.
      it "classifies the fork before rendering the recall" do
        ledger_tenant do
          BentoConsequenceLedger.create!(
            said: "reassurance-distinctiva-xyz", predicted: "b",
            shape: "request_reassurance", actual: "anterior"
          )
        end

        clear_enqueued_jobs
        post_chat!("outro homem tambem esta apaixonado por ti?")

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
        payload_system = LmStudio::Registry.adapter_for(:lm_studio).last_payload[:messages].first[:content]
        # Classified as jealousy, so it recalls jealousy entries -- there are none.
        # Assert on the entry's own text, NOT on the word "PASSIVO": that word also
        # appears in LEDGER_INSTRUCTION ("quando o bloco PASSIVO aparecer"), so
        # matching it would pass even when no recall was rendered at all.
        expect(payload_system).not_to include("reassurance-distinctiva-xyz")
      end

      it "is a no-op when nothing is pending" do
        clear_enqueued_jobs
        post_chat!("oi")

        expect(response).to have_http_status(:accepted)
        run_prompt_job!
      end
    end
  end
