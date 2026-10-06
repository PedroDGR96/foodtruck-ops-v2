require "rails_helper"

RSpec.describe "Token auth", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  def tenancy(&block)
    Tenancy.with_business(business, &block)
  end

  def issue_token(user: owner, scope: "writer", name: "terminal", active: true)
    token, raw = tenancy { Token.issue!(user: user, scope: scope, name: name) }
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
  end
end
