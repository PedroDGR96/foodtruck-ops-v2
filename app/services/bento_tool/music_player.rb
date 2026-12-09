# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require "cgi"

class BentoTool
  # Client for the HOST-side music player daemon.
  #
  # WHY HTTP AND NOT Process.spawn
  # -------------------------------
  # Bento runs inside the `bentolocal-ops` container. mpv is not installed in
  # that container, so the original `Process.spawn("mpv", ...)` failed with
  # ENOENT and could never play anything. The container shares the host network
  # namespace, which is exactly why her TTS daemons are reachable -- so this is
  # the same shape as bento-tts.py and bento-kokoro.py: a small loopback HTTP
  # service on the host that owns the player process.
  #
  # The daemon is the single authority on which process is hers. This client does
  # not track pids and never signals anything: it asks, and the daemon decides.
  # That is the consent rule made structural rather than remembered -- she cannot
  # stop a player she did not start, because she has no way to name one.
  #
  # Resolving and validating the filename stays HERE as well as in the daemon.
  # Two independent checks is deliberate: if this one is ever weakened the daemon
  # still refuses, and a bare filename is the only accepted shape either way.
  class MusicPlayer
    TIMEOUT = 4
    DEFAULT_URL = ENV.fetch("MUSIC_PLAYER_URL", "http://127.0.0.1:8140").freeze

    AUDIO_EXTENSIONS = %w[.mp3 .flac .m4a .ogg .opus .wav .aac .wma .aiff .ape].freeze
    MAX_NAME_CHARS = 255

    class PlayerUnavailable < StandardError; end
    class Rejected < StandardError; end

    def initialize(url: DEFAULT_URL, transport: nil)
      @url = url
      @transport = transport
    end

    def available?
      health.fetch("ok", false)
    rescue PlayerUnavailable
      false
    end

    def health
      request(:get, "/health")
    end

    def list(filter = "")
      uri = "/list"
      uri += "?filter=#{CGI.escape(filter.to_s)}" unless filter.to_s.empty?
      request(:get, uri).fetch("tracks", [])
    end

    def play(track)
      request(:post, "/play", { track: validate_name(track) })
    end

    # Stops only what the daemon itself started. It cannot be aimed at anything
    # else, because this method takes no argument that could name a process.
    def stop
      request(:delete, "/play")
    end

    def now_playing
      player = health["player"]
      return nil if player.nil? || player["running"] == false

      File.basename(player["path"].to_s, ".*")
    rescue PlayerUnavailable
      nil
    end

    # PUBLIC on purpose, and tested from the outside.
    #
    # The traversal rule is a property of this class, not an internal detail, so
    # it must be provable without reaching through `send`. The first version of
    # this spec called a private method and failed with NoMethodError -- which is
    # exactly the kind of green-looking red that gets mistaken for a pass.
    #
    # A bare filename, never a path. Any separator, any dotfile, anything
    # over-long: refused before a byte is sent.
    def validate_name(raw)
      name = raw.to_s.strip
      raise Rejected, "usa só o nome do ficheiro" if name.empty?
      raise Rejected, "nome demasiado longo" if name.length > MAX_NAME_CHARS
      if name.include?("/") || name.include?("\\") || name == ".." || name.start_with?(".")
        raise Rejected, "usa só o nome do ficheiro"
      end
      raise Rejected, "não parece áudio" unless AUDIO_EXTENSIONS.include?(File.extname(name).downcase)

      name
    end

    private

    def request(method, path, payload = nil)
      uri = URI.parse("#{@url}#{path}")
      http = Net::HTTP.new(uri.host, uri.port)
      http.open_timeout = TIMEOUT
      http.read_timeout = TIMEOUT

      klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method)
      request = klass.new(uri)
      request["Accept"] = "application/json"

      if payload
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(payload)
      end

      # Loopback only. The daemon is bound to 127.0.0.1 and this must never be
      # pointed at a network address by configuration alone.
      raise PlayerUnavailable, "só local" unless uri.host == "127.0.0.1" || uri.host == "localhost"

      response = @transport ? @transport.call(request) : http.request(request)
      body = begin
        JSON.parse(response.body.to_s)
      rescue JSON::ParserError
        {}
      end

      case response
      when Net::HTTPSuccess then body
      when Net::HTTPNotFound then raise Rejected, body["error"] || "não encontrado"
      else raise PlayerUnavailable, "HTTP #{response.code}"
      end
    rescue Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Net::OpenTimeout, Net::ReadTimeout,
           SocketError, IOError
      raise PlayerUnavailable, "o leitor não respondeu"
    end
  end
end
