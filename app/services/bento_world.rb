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

  def initialize(business:, mode: nil)
    @business = business
    @mode = mode.to_s.presence
  end

  def line
    f = facts
    [
      "Máquina: #{f['machine']}.",
      "Terminal/telefone: http://#{f['lan_host']}:#{f['terminal_port']}.",
      "Motor: #{f['primary_model']} em #{f['engine_url']}; reservas: #{f['spares']}.",
      "Raiz de arquivos: #{f['root']} (#{f['root_writable'] ? 'gravável' : 'só leitura'}).",
      "Hoje: #{f['date']} (#{f['weekday']}), #{f['now_utc']} UTC, fuso #{f['timezone']}.",
      "Casa: #{f['business']} (#{f['business_short_id']}), modo #{f['mode']}.",
      "#{f['files_count']} arquivo(s) compartilhado(s); STT #{f['stt']}; TTS #{f['tts']}."
    ].join(" ")
  end

  def facts
    root = BentoRuntimeDir.root
    spares = LmStudio::FallbackClient.from_env.spares.map do |spec|
      "#{spec[:model]}@#{spec[:client].base_url}"
    end
    spares = [ "nenhuma" ] if spares.empty?

    {
      "machine" => Socket.gethostname.to_s,
      "lan_host" => ENV.fetch("BENTO_LAN_HOST", LAN_HOST),
      "terminal_port" => ENV.fetch("BENTO_TERMINAL_PORT", TERMINAL_PORT),
      "terminal_url" => "http://#{ENV.fetch('BENTO_LAN_HOST', LAN_HOST)}:#{ENV.fetch('BENTO_TERMINAL_PORT', TERMINAL_PORT)}",
      "engine_url" => ENV.fetch("LM_STUDIO_URL", LmStudio::DEFAULT_URL),
      "primary_model" => ENV.fetch("BENTO_ENGINE_MODEL", LmStudio::DEFAULT_MODEL),
      "spares" => spares.join(", "),
      "root" => root.to_s,
      "root_writable" => root.directory? && File.writable?(root),
      "self_notes" => BentoSelfNotes.path.to_s,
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
