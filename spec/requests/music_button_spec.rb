require "rails_helper"

RSpec.describe "the music button on the console", type: :request do
  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }

  # The button was originally placed in _nav.html.erb. The console at :4002
  # renders console.html.erb and never loads that partial, so it was not on the
  # page at all. This spec asserts it is on the page the console ACTUALLY serves,
  # which is the only assertion worth having.
  it "renders the random-track button on the console page" do
    login_as owner, scope: :user
    get "/"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("music-random")
    expect(response.body).to include("♫")
    expect(response.body).to include(v1_chat_music_random_path)
  end

  # Playing sound in Pedro's house is not a read-only act, so a read_only session
  # must not be offered the control at all.
  it "hides the button from a read_only session" do
    read_only = Tenancy.with_business(business) { create(:user, :owner, business: business, read_only: true) }
    login_as read_only, scope: :user
    get "/"

    expect(response.body).not_to include("music-random")
  end
end
