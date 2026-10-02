# frozen_string_literal: true

# Plays a random track from Bento's library, for Pedro, from the console.
#
# The button is PEDRO's control and deliberately not one of her tools: she
# chooses her own music, this is the control he reaches for. Two actors, two
# surfaces. Nothing here is in her manifest.
#
# The browser calls the Rails app, which calls the host daemon over loopback. The
# browser never speaks to the daemon directly -- it is loopback-only on the host,
# and putting the app in the middle keeps the consent rules in one place instead
# of duplicating them in client-side JavaScript where they would not be auditable.
#
# What this CANNOT do, by construction:
#   - stop anything except the daemon's own tracked player: the request carries no
#     process id, and the endpoint takes no argument that could name one
#   - reach a path outside the library: no filename is ever built here, only drawn
#     from the daemon's own listing
class MusicRandomController < ApplicationController
  before_action :authorize_music!

  def show
    player = player_client.health["player"]

    if params[:stop] == "1"
      result = player_client.stop
      return render(json: { stopped: result["stopped"], track: nil })
    end

    # Toggle: if our track is already going, this press means stop.
    if player.is_a?(Hash) && player["running"]
      result = player_client.stop
      return render(json: { stopped: true, track: File.basename(player["path"].to_s, ".*") })
    end

    track = random_track(player)
    return render(json: { error: "a biblioteca está vazia" }, status: :service_unavailable) if track.nil?

    outcome = player_client.play(track)
    render(json: { stopped: false, track: outcome["track"] })
  rescue BentoTool::MusicPlayer::Rejected => e
    render(json: { error: e.message }, status: :unprocessable_entity)
  rescue BentoTool::MusicPlayer::PlayerUnavailable => e
    render(json: { error: e.message }, status: :service_unavailable)
  end

  private

  def player_client
    @player_client ||= BentoTool::MusicPlayer.new
  end

  # Drawn from the daemon's own listing, never assembled here. Excludes whatever
  # is playing so a second press cannot hand back the same song.
  def random_track(player)
    current = player.is_a?(Hash) ? File.basename(player["path"].to_s) : nil
    pool = player_client.list.reject { |t| t == current }
    pool = player_client.list if pool.empty?
    pool.sample
  end

  # Same rule the tool surface uses: playing sound is not a read-only act, and a
  # session flagged read-only must not be able to start it.
  def authorize_music!
    if current_user&.read_only?
      render(json: { error: "sessão só de leitura" }, status: :forbidden)
    elsif BentoTool.writing?("music_play")
      authorize :bento_chat, :show?
    else
      render(json: { error: "música não habilitada" }, status: :forbidden)
    end
  end
end
