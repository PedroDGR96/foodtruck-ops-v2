# frozen_string_literal: true

require "socket"

# The *position* block: "onde estou" — machine, ports, engine map, file root,
# today's date. BentoSelfNotes and the status bar tell Bento what she is and
# how the terminal feels; this block tells her where she physically sits. It is
# read freshly on every prompt (create() appends BentoWorld.block to the system
# block), and is re-queryable at runtime through the @tool:world / @tool:status
# tools. Facts are cheap local reads plus a tenant-scoped count — no network:
# reachability is BentoStatus's job, not this block's.
class BentoWorld
  WORLD_SEPARATOR = "\n\n===== ONDE ESTOU — localização e mapa =====\n".freeze

  LAN_HOST = "192.168.0.172".freeze
  TERMINAL_PORT = "3087".freeze
  WEEKDAYS = %w[domingo segunda-feira terça-feira quarta-feira quinta-feira sexta-feira sábado].freeze

  def self.block(business: Current.business, mode: nil)
    "#{WORLD_SEPARATOR}#{line(business: business, mode: mode)}\n\n#{BentoTool.manifest}"
  end

  def self.line(business: Current.business, mode: nil)
    new(business: business, mode: mode).line
  end

    def self.facts(business: Current.business, mode: nil)
      new(business: business, mode: mode).facts
    end

    # The volatile half of the world facts. Travels with the status line at the
    # end of the final user message so the rest of the world block stays a
    # cacheable prefix. She still knows the time; it just arrives after the
    # conversation rather than before it.
    def self.clock(business: Current.business, mode: nil)
      new(business: business, mode: mode).clock
    end


  def initialize(business:, mode: nil)
    @business = business
    @mode = mode.to_s.presence
  end

    # Whose house this is. `bento?` rather than `read_only?`, for the same reason
    # the system block is gated on it: read_only is a permission, this is an
    # identity, and a writable stranger is still a stranger.
    #
    # The topology below is the third and last leak, and the only one RLS was
    # never in a position to catch -- none of these strings come from a tenant
    # table. hostname, the LAN host and terminal port, the engine URL, the loaded
    # model, the fallback fleet and the absolute file root are all process-level
    # reads, and `facts` handed every one of them to every profile on every
    # prompt and every @tool:world call. Tenant isolation was fully intact the
    # whole time; a second being was still told the real hostname, the address
    # his terminal answers on and where the files live on disk.
    #
    # None of it is per-tenant, none of it is derived from the business, and a
    # non-Bento profile has no legitimate use for it: it identifies the host, it
    # enumerates the engines, and it hands over a filesystem path. Blanked, not
    # hidden -- a key that is present but empty would still tell a reader that a
    # value exists somewhere.
    def own_house?
      BentoProfile.bento?(@business&.id)
    end

    def line
      f = facts
      clauses = []
      if own_house?
        clauses << "Máquina: #{f['machine']}."
        clauses << "Terminal/telefone: http://#{f['lan_host']}:#{f['terminal_port']}."
        clauses << "Motor: #{f['primary_model']} em #{f['engine_url']}; reservas: #{f['spares']}."
        clauses << "Raiz de arquivos: #{f['root']} (#{f['root_writable'] ? 'gravável' : 'só leitura'})."
      end
      # The time of day moved to .clock — it is the only fact here that changes
      # within a conversation, and it sat at the end of the system block, which
      # is exactly where it broke llama.cpp's prefix cache and pushed the whole
      # message history outside the reusable prefix. The date and weekday are
      # stable for a day, so they stay.
      clauses << "Hoje: #{f['date']} (#{f['weekday']}), fuso #{f['timezone']}."
      clauses << "Casa: #{f['business']} (#{f['business_short_id']}), modo #{f['mode']}."
      clauses << "#{f['files_count']} arquivo(s) compartilhado(s); STT #{f['stt']}; TTS #{f['tts']}."
      clauses.join(" ")
    end

    # The volatile remainder of the world facts. Travels with the status line at
    # the end of the final user message, so the rest of the world block stays a
    # cacheable prefix. She still knows the time; it just arrives after the
    # conversation rather than before it.
    def clock
      "Agora: #{facts['now_utc']} UTC."
    end

  def facts
    root = BentoRuntimeDir.root
    spares = LmStudio::FallbackClient.from_env.spares.map do |spec|
      "#{spec[:model]}@#{spec[:client].base_url}"
    end
    spares = [ "nenhuma" ] if spares.empty?

    topology = own_house? ? {
      "machine" => Socket.gethostname.to_s,
      "lan_host" => ENV.fetch("BENTO_LAN_HOST", LAN_HOST),
      "terminal_port" => ENV.fetch("BENTO_TERMINAL_PORT", TERMINAL_PORT),
      "terminal_url" => "http://#{ENV.fetch('BENTO_LAN_HOST', LAN_HOST)}:#{ENV.fetch('BENTO_TERMINAL_PORT', TERMINAL_PORT)}",
      "engine_url" => ENV.fetch("LM_STUDIO_URL", LmStudio::DEFAULT_URL),
      "primary_model" => ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL),
      "spares" => spares.join(", "),
      "root" => root.to_s,
      "root_writable" => root.directory? && File.writable?(root),
      "self_notes" => BentoSelfNotes.path.to_s
    } : {}

    {
      # House/topology first, so a reader of the keys alone sees that this group
      # is the gated one. Every key is present for Bento and absent-by-emptiness
      # for anyone else -- the shape is stable, the values are not shared.
      **topology,
      "files_count" => Current.business_id.present? ? BentoFile.count : 0,
      "date" => Date.today.strftime("%d/%m/%Y"),
      "weekday" => WEEKDAYS[Time.current.wday],
      "now_utc" => Time.current.utc.strftime("%H:%M"),
      "timezone" => Time.zone.name.presence || ENV.fetch("TZ", "n/d"),
      "business" => @business&.name.to_s,
      "business_short_id" => @business&.id.to_s[0, 8].to_s,
      "mode" => @mode.presence || Current.chat_mode.presence || "smart",
      "stt" => SpeechToText::Registry.enabled? ? "on" : "off",
      "tts" => @business&.settings&.dig("bento", "ui", "speech") != false ? "on" : "off",
      "build" => BentoBuild::SHA
    }
  end
end
