require "rails_helper"

RSpec.describe "BentoChat", type: :request do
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

    it "server-renders history as terminal lines and skips system rows" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "bento, resumo do dia")
        create(:bento_message, business: business, role: "assistant",
                               content: "hoje tem 3 pendências\ne depois o jantar",
                               reasoning_content: "recuperando agenda ativa",
                               model: "qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp")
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
  end

  describe "POST /v1/chat/completions" do
    it "rejects unauthenticated requests" do
      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:unauthorized)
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

    it "runs the full path: save user, splice history + recall, forward to the mock, persist assistant, echo the reply" do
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

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq(mock.send(:default_reply))
      expect(response.media_type).to eq("application/json")

      payload = mock.last_payload
      expect(payload[:model]).to eq("qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp")
      expect(payload[:max_tokens]).to eq(1600)
      expect(payload[:temperature]).to eq(0.85)
      expect(payload[:messages].length).to eq(3)
      expect(payload[:messages].first[:role]).to eq("system")
      expect(payload[:messages].first[:content]).to include("===== MEMÓRIA — o que nós somos =====")
      expect(payload[:messages].first[:content]).to include("EU: ontem pedi resumo do deploy")
      expect(payload[:messages].first[:content]).not_to include("MODO COBERTO")
      # Bounded window (oldest first), then the current user message last; the
      # just-saved request row is excluded from history so it appears once.
      expect(payload[:messages][1]).to eq({ role: "user", content: "ontem pedi resumo do deploy" })
      expect(payload[:messages].last).to eq({ "role" => "user", "content" => "oi bento" })
      contents = payload[:messages][1..].map { |message| message["content"] || message[:content] }
      expect(contents.count("oi bento")).to eq(1)
      # TTS_ENABLED is unset here, so no speech job may be enqueued.
      assert_no_enqueued_jobs only: SpeakJob

      tenancy do
        user_row = BentoMessage.where(role: "user").order(:created_at).last
        assistant = BentoMessage.where(role: "assistant").order(:created_at).last
        expect(user_row.content).to eq("oi bento")
        expect(user_row.user_id).to eq(owner.id)
        expect(assistant.content).to eq("Olá, Pedro! 🌗 Estou de vigia.")
        expect(assistant.reasoning_content).to eq("Retomei a âncora; estou em casa.")
        expect(assistant.model).to eq("qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp")
        expect(assistant.user_id).to be_nil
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
      end

      expect(response).to have_http_status(:ok)
      assert_enqueued_jobs 1, only: SpeakJob
      expect(enqueued_jobs.first[:args]).to eq([ "Olá, Pedro! 🌗 Estou de vigia." ])
    end

    it "passes upstream errors through and persists no assistant row" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id, content: "pré-existente")
      end
      error_reply = { "error" => { "message" => "mi50: at concurrency limit (2)" } }
      mock = LmStudio::MockClient.new(reply: error_reply, status: 502)
      LmStudio::Registry.register(:lm_studio, mock)
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi bento" } ] },
           as: :json

      expect(response).to have_http_status(:bad_gateway)
      expect(JSON.parse(response.body)).to eq(error_reply)

      tenancy do
        expect(BentoMessage.where(role: "assistant")).to be_empty
        expect(BentoMessage.where(role: "user").count).to eq(2)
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
      expect(rows.map { |row| row["content"] }).not_to include("bloco injetado")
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

  describe "GET /v1/chat/speech (server-side reply audio)" do
    it "redirects unauthenticated guests to sign in" do
      get "/v1/chat/speech", params: { text: "oi bento" }

      expect(response).to redirect_to(new_user_session_path)
    end

    it "returns the synthesized WAV for the requested text" do
      allow(BentoTts).to receive(:synthesize).with("oi bento").and_return("RIFFfakewave")
      login_as owner, scope: :user

      get "/v1/chat/speech", params: { text: "oi bento" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("audio/wav")
      expect(response.body).to eq("RIFFfakewave")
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

    it "downloads the stored bytes with the shared name" do
      tenancy do
        file = create(:bento_file, business: business, user: owner, name: "relatorio.txt")
        file.blob.attach(io: StringIO.new("RELATORIO-DE-VENDAS"), filename: "relatorio.txt", content_type: "text/plain")
        @target = file.id
      end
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

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:ok)
      expect(mock.last_payload[:messages].first[:content])
        .to include("MODO COBERTO — OPERADOR CODER")
    end

    it "starts the covert conversation clean: own identity, no shared chat thread, archive still reachable" do
      tenancy do
        create(:bento_message, business: business, role: "user", user_id: owner.id,
                               content: "ontem pedi resumo do deploy", created_at: 2.hours.ago)
        create(:bento_message, business: business, role: "assistant",
                               content: "resposta de ontem", created_at: 1.hour.ago)
      end
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      login_as coder, scope: :user

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:ok)
      payload = mock.last_payload
      system = payload[:messages].first[:content]

      # Own fresh identity, not the shared soul/memory block.
      expect(system).to include("CONTEXTO INICIAL DO MÓDULO COBERTO")
      # No verbatim shared thread: system + the new user message only.
      contents = payload[:messages].map { |message| message[:content] || message["content"] }
      expect(payload[:messages].length).to eq(2)
      expect(contents).not_to include("ontem pedi resumo do deploy")
      expect(contents).not_to include("resposta de ontem")
      # Memory is still reachable through the archive digest.
      expect(system).to include("===== ARQUIVO — sessões anteriores =====")
      expect(system).to include("EU: ontem pedi resumo do deploy")
    end
  end
end
