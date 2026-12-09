require "rails_helper"

RSpec.describe "music awareness in the trailing status block", type: :request do
  # `cacheable-prompt-prefix` shipped this as BentoMusic#status_line reading a
  # PLAYBACK_LOG that only BentoMusic.play writes. The running branch has no
  # BentoMusic -- playback goes through BentoTool::MusicPlayer, which already
  # exposes now_playing. Merging would have left two notions of "now playing", the
  # new one usually empty, so this is wired to the player that drives mpv.
  let(:business) { create(:business) }
  let(:owner) { Tenancy.with_business(business) { create(:user, :owner, business: business) } }
  let(:stranger) { Tenancy.with_business(business) { create(:user, :cashier, business: business) } }
  let(:source) { Rails.root.join("app/controllers/bento_chat_controller.rb").read }

  before do
    # Both BentoStatus#own_house? and BentoWorld#own_house? delegate to this
    # predicate, and it is the identity check the music gate uses.
    allow(BentoProfile).to receive(:bento?).and_return(true)
    login_as owner, scope: :user
  end

  def chat(message = "oi")
    post "/v1/chat/completions",
         params: { model: "bento-mvp", messages: [ { role: "user", content: message } ] },
         as: :json
  end

  # RequestBuilder folds the trailing block into the message list, so that is where
  # it has to be read back from.
  def captured_trailing_block
    block = nil
    allow(BentoPromptJob).to receive(:perform_later) do |_bid, _mid, opts|
      payload = opts.fetch("payload")
      messages = payload[:messages] || payload["messages"]
      # Everything after the leading system block is the trailing material.
      block = Array(messages).drop(1).map { |m| m[:content] || m["content"] }.compact.join("\n")
    end
    chat
    block.to_s
  end

  def player_playing(track)
    allow(BentoTool::MusicPlayer).to receive(:new)
      .and_return(instance_double(BentoTool::MusicPlayer, now_playing: track))
  end

  it "tells her what is playing, so she can react to it" do
    player_playing("Papoula")

    block = captured_trailing_block

    expect(block).to include("MÚSICA")
    expect(block).to include("Papoula")
  end

  # now_playing returns "" for a running player whose path is absent
  # (File.basename(nil.to_s, ".*") => ""). An empty music line would otherwise sit
  # in her context forever telling her nothing.
  it "says nothing when the player reports a blank track" do
    player_playing("")

    expect(captured_trailing_block).not_to include("MÚSICA")
  end

  it "says nothing when the player is idle" do
    player_playing(nil)

    expect(captured_trailing_block).not_to include("MÚSICA")
  end

  # The status line is a courtesy, not a dependency, and this call sits on the
  # request path with MusicPlayer::TIMEOUT == 4. A dead daemon must cost the music
  # line and nothing else -- not the turn.
  it "still answers when the player daemon is unreachable" do
    allow(BentoTool::MusicPlayer).to receive(:new)
      .and_raise(BentoTool::MusicPlayer::PlayerUnavailable)

    expect { chat }.not_to raise_error
    expect(response).to have_http_status(:accepted)
  end

  # One mpv daemon serves every tenant on the box, so what is playing is host
  # state. BentoStatus withholds its probe chain from a stranger for the same
  # reason; without this gate one business learns what another is playing.
  it "withholds music state from a tenant that is not the house" do
    player_playing("Papoula")
    allow(BentoProfile).to receive(:bento?).and_return(false)
    login_as stranger, scope: :user

    block = nil
    allow(BentoPromptJob).to receive(:perform_later) do |_bid, _mid, opts|
      payload = opts.fetch("payload")
      messages = payload[:messages] || payload["messages"]
      block = Array(messages).drop(1).map { |m| m[:content] || m["content"] }.compact.join("\n")
    end
    chat

    expect(block).not_to include("MÚSICA")
    expect(block).not_to include("Papoula")
  end

  it "keeps the music line in the trailing block, not the cached system prefix" do
    player_playing("Papoula")

    system_block = nil
    allow(BentoPromptJob).to receive(:perform_later) do |_bid, _mid, opts|
      payload = opts.fetch("payload")
      messages = payload[:messages] || payload["messages"]
      system_block = Array(messages).first.to_h.values_at(:content, "content").compact.first
    end
    chat

    expect(system_block).to be_present
    expect(system_block).not_to include("Papoula")
  end

  it "asks the player that drives mpv, never a second playback log" do
    expect(source).to include("BentoTool::MusicPlayer.new.now_playing")
    expect(source).not_to include("music-now-playing.json")
  end

  it "asks the player at most once per turn" do
    player = instance_double(BentoTool::MusicPlayer, now_playing: "Papoula")
    allow(BentoTool::MusicPlayer).to receive(:new).and_return(player)

    expect(BentoTool::MusicPlayer).to receive(:new).once.and_return(player)
    chat
  end
end
