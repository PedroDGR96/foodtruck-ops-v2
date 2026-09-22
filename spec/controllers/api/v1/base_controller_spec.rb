require "rails_helper"

RSpec.describe Api::V1::BaseController, type: :controller do
  let(:business) { create(:business) }
  let(:user) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  controller(Api::V1::BaseController) do
    def index
      case params[:scenario]
      when "ok"
        render_record({ email: current_user.email })
      when "collection"
        records = paginate(User.all)
        render_collection(records)
      when "forbidden"
        require_writer!
        render_record({ ok: true })
      when "not_found"
        raise ActiveRecord::RecordNotFound
      when "bad_request"
        raise ActionController::ParameterMissing, :scenario
      when "invalid"
        record = User.new(name: nil)
        record.valid?
        raise ActiveRecord::RecordInvalid, record
      end
    end
  end

  def issue_token(scope)
    Tenancy.with_business(business) { Token.issue!(user: user, scope: scope, name: "api") }
  end

  def request_with_token(raw, params = {})
    request.headers["Authorization"] = "Bearer #{raw}"
    get :index, params: params
  end

  it "authenticates a valid bearer token inside the tenant" do
    _token, raw = issue_token("reader")

    expect(request_with_token(raw, scenario: "ok")).to have_http_status(:ok)
    expect(response.parsed_body["data"]["email"]).to eq(user.email)
  end

  it "stamps last_used_at on the token" do
    token, raw = issue_token("reader")

    expect { request_with_token(raw, scenario: "ok") }
      .to change { token.reload.last_used_at }.from(nil)
  end

  it "rejects a missing or unknown bearer token" do
    get :index, params: { scenario: "ok" }
    expect(response).to have_http_status(:unauthorized)

    request_with_token("not-a-real-token", scenario: "ok")
    expect(response).to have_http_status(:unauthorized)
  end

  it "rejects inactive and expired tokens" do
    token, raw = issue_token("reader")
    token.update!(active: false)
    expect(request_with_token(raw, scenario: "ok")).to have_http_status(:unauthorized)

    token, raw = issue_token("reader")
    token.update!(expires_at: 1.hour.ago)
    expect(request_with_token(raw, scenario: "ok")).to have_http_status(:unauthorized)
  end

  it "enforces the writer scope for writes" do
    _token, raw = issue_token("reader")
    expect(request_with_token(raw, scenario: "forbidden")).to have_http_status(:forbidden)
    expect(response.parsed_body["error"]).to eq("Write access required")

    _token, raw = issue_token("writer")
    expect(request_with_token(raw, scenario: "forbidden")).to have_http_status(:ok)
  end

  it "paginates collections with header metadata" do
    3.times { Tenancy.with_business(business) { create(:user, :owner, business: business) } }
    _token, raw = issue_token("reader")

    request_with_token(raw, scenario: "collection", per_page: "2", page: "2")
    meta = response.parsed_body["meta"]

    expect(meta["total_count"]).to eq(4)
    expect(meta["page"]).to eq(2)
    expect(meta["per_page"]).to eq(2)
    expect(meta["total_pages"]).to eq(2)
    expect(response.headers["X-Total-Count"]).to eq("4")
    expect(response.headers["X-Page"]).to eq("2")
    expect(assigns(:pagination)[:per_page]).to eq(2)
  end

  it "clamps pagination bounds and renders empty pages safely" do
    _token, raw = issue_token("reader")

    request_with_token(raw, scenario: "collection", per_page: "1000", page: "-3")
    meta = response.parsed_body["meta"]

    expect(meta["per_page"]).to eq(100)
    expect(meta["page"]).to eq(1)
  end

  it "renders JSON errors for common exceptions" do
    _token, raw = issue_token("reader")

    request_with_token(raw, scenario: "not_found")
    expect(response).to have_http_status(:not_found)

    request_with_token(raw, scenario: "bad_request")
    expect(response).to have_http_status(:bad_request)

    request_with_token(raw, scenario: "invalid")
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["errors"]).to be_present
  end
end
