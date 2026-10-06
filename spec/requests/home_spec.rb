require "rails_helper"

RSpec.describe "Home", type: :request do
  let(:business) { create(:business) }

  def staff(role)
    Tenancy.with_business(business) { create(:user, role, business: business) }
  end

  it "renders the dashboard to every staff role" do
    [ :owner, :cashier, :kitchen ].each do |role|
      login_as staff(role), scope: :user
      get "/home"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Bem-vindo")
      expect(response.body).to include(I18n.t("roles.#{role}"))
      expect(response.body).to include(business.name)
      logout(:user)
    end
  end
end
