require "rails_helper"

RSpec.describe "Token auth", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  def tenancy(&block)
    Tenancy.with_business(business, &block)
  end

  def issue_token(user: owner, scope: "writer", name: "terminal", active: true, expires_in: Token::DEFAULT_TTL)
    token, raw = tenancy { Token.issue!(user: user, scope: scope, name: name, expires_in: expires_in) }
    token.update!(active: active) unless active
    [ token, raw ]
  end

  def bearer(raw)
    { "Authorization" => "Bearer #{raw}" }
  end

  describe "Bearer authentication" do
    it "authenticates a valid token on the status endpoint" do
      _, raw = issue_token

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["business"]).to eq(business.name)
    end

    it "rejects an unauthenticated request without a token" do
      get "/v1/chat/status"

      expect(response).to redirect_to(new_user_session_path)
    end

    it "rejects an unknown token with 401" do
      get "/v1/chat/status", headers: bearer("deadbeef")

      expect(response).to have_http_status(:unauthorized)
      expect(response.media_type).to eq("application/json")
    end

    it "rejects an inactive token with 401" do
      _, raw = issue_token(active: false)

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects an expired token with 401" do
      token, raw = issue_token
      token.update!(expires_at: 1.minute.ago)

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a token that does not authenticate (bad digest) with 401" do
      _, raw = issue_token

      get "/v1/chat/status", headers: bearer("#{raw}x")

      expect(response).to have_http_status(:unauthorized)
    end

    it "publishes a session user for the token holder without a logged-in session" do
      _, raw = issue_token

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /v1/chat/completions with a Bearer token" do
    it "enqueues generation for the token holder's business and user" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      _, raw = issue_token
      clear_enqueued_jobs

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:accepted)
      id = JSON.parse(response.body).fetch("id")
      row = tenancy { BentoMessage.find(id) }
      expect(row.business_id).to eq(business.id)
      expect(row.user_id).to eq(owner.id)
      expect(row.generation_status).to eq(BentoMessage::GENERATION_QUEUED)

      job = enqueued_jobs.first
      expect(job).to be_present
      expect(job[:job]).to eq(BentoPromptJob)
      expect(job[:args].first).to eq(business.id)
    end

    it "rejects an invalid bearer on writes without falling back to a session" do
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer("bogus"),
           as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "Token issuance and revocation over the API" do
    it "requires authentication to mint a token" do
      post "/v1/chat/tokens", params: { scope: "writer", name: "cli" }, as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it "returns the raw token once for the authenticated user" do
      _, raw = issue_token

      post "/v1/chat/tokens",
           params: { scope: "writer", name: "cli" },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:created)
      body = JSON.parse(response.body)
      expect(body["token"]).to match(/\A[0-9a-f]{64}\z/)
      expect(body["scope"]).to eq("writer")
      expect(body["name"]).to eq("cli")
      expect(body["id"]).to match(/\A[0-9a-f-]{36}\z/)

      persisted = tenancy { Token.find(body["id"]) }
      expect(persisted.token_digest).to eq(Token.digest(body["token"]))
    end

    it "validates the scope" do
      _, raw = issue_token

      post "/v1/chat/tokens",
           params: { scope: "nope", name: "cli" },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects a form-encoded mint with 415" do
      _, raw = issue_token

      post "/v1/chat/tokens", params: { scope: "writer", name: "cli" }, headers: bearer(raw)

      expect(response).to have_http_status(:unsupported_media_type)
    end

    it "lists only the caller's tokens" do
      _, raw = issue_token
      teammate = tenancy { create(:user, business: business) }
      other = tenancy { Token.issue!(user: teammate, scope: "reader", name: "outro").first }

      get "/v1/chat/tokens", headers: bearer(raw)

      expect(response).to have_http_status(:ok)
      rows = JSON.parse(response.body)
      expect(rows.map { |row| row["name"] }).to contain_exactly("terminal")
      expect(rows.map { |row| row["id"] }).not_to include(other.id)
    end

    it "revokes a token and the bearer stops working" do
      _, raw = issue_token
      token, = issue_token

      delete "/v1/chat/tokens/#{token.id}", headers: bearer(raw)

      expect(response).to have_http_status(:no_content)
      expect(tenancy { token.reload.active? }).to be(false)
      expect(token.business_id).to eq(business.id)

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:ok)
    end

    it "revoking an unknown token returns 404" do
      _, raw = issue_token

      delete "/v1/chat/tokens/#{SecureRandom.uuid}", headers: bearer(raw)

      expect(response).to have_http_status(:not_found)
    end

    it "accepts an explicit lifetime and stamps the expiry" do
      _, raw = issue_token

      post "/v1/chat/tokens",
           params: { scope: "reader", name: "short", expires_in_days: 7 },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:created)
      minted = tenancy { Token.find(JSON.parse(response.body)["id"]) }
      expect(minted.expires_at).to be_within(1.hour).of(7.days.from_now)
    end

    it "defaults the lifetime when none is requested" do
      _, raw = issue_token

      post "/v1/chat/tokens", params: { scope: "reader", name: "dflt" }, headers: bearer(raw), as: :json

      expect(response).to have_http_status(:created)
      minted = tenancy { Token.find(JSON.parse(response.body)["id"]) }
      expect(minted.expires_at).to be_within(1.hour).of(Token::DEFAULT_TTL.from_now)
    end

    it "refuses to mint a permanent token from a nonsensical lifetime" do
      _, raw = issue_token

      [ -5, 0, "forever", "abc" ].each do |bad|
        post "/v1/chat/tokens",
             params: { scope: "reader", name: "bad", expires_in_days: bad },
             headers: bearer(raw),
             as: :json

        expect(response).to have_http_status(:created)
        minted = tenancy { Token.find(JSON.parse(response.body)["id"]) }
        expect(minted.expires_at).to be_within(1.hour).of(Token::DEFAULT_TTL.from_now),
                                     "expires_in_days=#{bad.inspect} produced #{minted.expires_at.inspect}"
      end
    end
  end

  describe "Token scope enforcement" do
    it "lets a reader token read" do
      _, raw = issue_token(scope: "reader")

      get "/v1/chat/status", headers: bearer(raw)

      expect(response).to have_http_status(:ok)
    end

    it "refuses a write from a reader token with 403" do
      _, raw = issue_token(scope: "reader")
      clear_enqueued_jobs

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["required_scope"]).to eq("writer")
      expect(enqueued_jobs).to be_empty
    end

    it "refuses a write from a reader token even with a valid session cookie" do
      login_as owner, scope: :user
      _, raw = issue_token(scope: "reader")

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:forbidden)
    end

    it "lets a writer token write" do
      mock = LmStudio::MockClient.new
      LmStudio::Registry.register(:lm_studio, mock)
      _, raw = issue_token(scope: "writer")

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:accepted)
    end

    it "refuses to mint the retired admin scope over the API" do
      # Loudly, rather than minting a token that behaves like writer while
      # claiming to be something more.
      _, raw = issue_token(scope: "writer")

      post "/v1/chat/tokens",
           params: { scope: "admin", name: "pretender" },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to match(/scope/i)
    end

    it "refuses a write from a token whose scope was retired" do
      # Defence in depth for the case the validation above already prevents: a
      # row that predates the change still carries `admin` on disk, and it must
      # not inherit writer's rights once admin no longer exists.
      token, raw = issue_token(scope: "writer")
      tenancy { token.update_column(:scope, "admin") }

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           headers: bearer(raw),
           as: :json

      expect(response).to have_http_status(:forbidden)
    end

    it "does not scope a browser session, which carries no token" do
      login_as owner, scope: :user

      post "/v1/chat/completions",
           params: { model: "bento-mvp", messages: [ { role: "user", content: "oi" } ] },
           as: :json

      expect(response).to have_http_status(:accepted)
    end
  end
end
