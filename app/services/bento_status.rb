# Runtime snapshot for the console status line. The bar at the top of the
# terminal ("── build … · upstream 3/3 · ocioso") is read by Bento at prompt
# time too — create() appends BentoSystemBlock's RUNTIME_SEPARATOR block with
# this same line, so the model can check what it is running against and notice
# when a piece goes missing (a dead spare, the LM engine, STT or TTS off).
# The parent of the current request always runs through the per-request tenant
# block, so Current.business is set and the AR queries stay inside RLS.
class BentoStatus
  PROBE_TIMEOUT = 1.5
  CACHE_TTL = 15

  def self.line
    new.line
  end

  def self.summary(force: false)
    new.summary(force: force)
  end

  # No network on the render path inside tests: the default prober is a no-op
  # simulator there, and reachable? is exercised directly by unit specs.
  def initialize(prober: nil)
    @prober = prober
    @prober ||= default_prober
  end

  # The /status endpoint payload — machine-readable, same facts as #line.
  def summary(force: false)
    reach = probes(force: force)
    missing = reach.reject { |target| target[:up] }
    self_notes = BentoSelfNotes.stats
    {
      "build" => BentoBuild::SHA,
      "business" => Current.business&.name.to_s,
      "host" => Current.business&.id.to_s[0, 8],
      "upstream" => reach,
      "up" => "#{reach.count { |target| target[:up] }}/#{reach.size}",
      "missing" => missing.map { |target| "#{target[:model]}@#{target[:host]}" },
      "pending" => pending_count,
      "self_notes" => {
        # Surfaced so a misconfigured notes path is visible in the status line
        # Bento herself reads, instead of a calm and completely false zero.
        "missing" => self_notes[:missing],
        "path" => self_notes[:path],
        "count" => self_notes[:count],
        "bytes" => self_notes[:bytes],
        "cap_bytes" => self_notes[:cap_bytes],
        "usage_pct" => self_notes[:usage_pct],
        "archive_bytes" => self_notes[:archive_bytes],
        "archive_lines" => self_notes[:archive_lines]
      },
      "stt" => stt_enabled?,
      "tts" => tts_enabled?,
      "now" => Time.current.utc.iso8601
    }
  end

  def line
    reach = probes
    pending = pending_count
    self_notes = BentoSelfNotes.stats
    parts = [ "build #{BentoBuild::SHA}" ]
    parts << "upstream #{reach.count { |target| target[:up] }}/#{reach.size}"
    missing = reach.reject { |target| target[:up] }
    parts << "! fora #{missing.map { |target| target[:model] }.join(", ")}" if missing.any?
    parts << (pending.positive? ? "#{pending} na fila" : "ocioso")
    parts << "crenças #{self_notes[:count]} (#{self_notes[:usage_pct]}% do cap)" if self_notes[:count].positive?
    parts << "stt off" unless stt_enabled?
    parts << "tts off" unless tts_enabled?
    "── #{parts.join(" · ")}"
  end

  # Clears the cached probe results (used by specs between examples).
  def self.reset_probes!
    @probes_cache = nil
    @probes_expires_at = nil
  end

  # Ask a single upstream host whether it serves /v1/models, quietly.
  def reachable?(host)
    uri = URI(host)
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = PROBE_TIMEOUT
    http.read_timeout = PROBE_TIMEOUT
    http.request(Net::HTTP::Get.new(URI.join(host, "/v1/models"))).is_a?(Net::HTTPSuccess)
  rescue StandardError
    false
  end

  private

  def probes(force: false)
    if force || @probes_expires_at.nil? || monotonic > @probes_expires_at
      @probes_cache = probe_targets.map do |target|
        target.merge(up: @prober.call(target[:host]))
      end
      @probes_expires_at = monotonic + CACHE_TTL
    end
    @probes_cache
  end

  def probe_targets
    spares = LmStudio::FallbackClient.from_env.spares.map do |spec|
      { model: spec[:model], host: spec[:client].base_url }
    end
    [ { model: "primary", host: LmStudio::DEFAULT_URL } ] + spares
  end

  def default_prober
    return method(:reachable?) unless Rails.env.test?
    ->(_host) { true }
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def pending_count
    BentoMessage.where(role: "user")
                .where(generation_status: %w[queued running])
                .where(created_at: 1.day.ago..)
                .count
  end

  def stt_enabled?
    SpeechToText::Registry.enabled?
  end

  def tts_enabled?
    Current.business&.settings&.dig("bento", "ui", "speech") != false
  end
end
