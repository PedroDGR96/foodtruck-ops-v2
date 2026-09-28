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
  CACHE_MUTEX = Mutex.new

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

  # The cache lives on the CLASS, not the instance. Every entry point above
  # (BentoStatus.line, .summary) builds a throwaway `new`, so an instance-level
  # cache was thrown away the instant it was filled and the 15s TTL never
  # actually saved a single probe. The mutex is what makes the class-level
  # cache safe under Puma's threads.
  def self.reset_probes!
    CACHE_MUTEX.synchronize do
      @probes_cache = nil
      @probes_expires_at = nil
    end
  end

  def self.cached_probes(force:)
    CACHE_MUTEX.synchronize do
      fresh = @probes_cache && @probes_expires_at && monotonic <= @probes_expires_at
      force || !fresh ? nil : @probes_cache
    end
  end

  def self.store_probes(value)
    CACHE_MUTEX.synchronize do
      @probes_cache = value
      @probes_expires_at = monotonic + CACHE_TTL
    end
    value
  end

  def self.monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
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
    self.class.cached_probes(force: force) || self.class.store_probes(run_probes)
  end

  # Probes run concurrently. PROBE_TIMEOUT is 1.5s per host and this sits on the
  # chat render path, so a fully-down chain used to block the page for
  # 1.5s x (number of upstreams) before anything drew. Concurrently the whole
  # chain costs about one timeout. `ups` is pre-filled with false so a prober
  # that outlives the join degrades to "unreachable" instead of nil or a hang.
  def run_probes
    targets = probe_targets
    ups = Array.new(targets.size, false)
    targets.each_index.map do |i|
      # A prober that RAISES must not take the chat page down with it, and must
      # not abandon the threads we have not joined yet. Thread#join re-raises
      # whatever killed the thread, so the rescue has to live inside the thread,
      # not around the join. Every prober is independent, so one dead host
      # reading false is a complete and truthful answer.
      Thread.new do
        ups[i] = @prober.call(targets[i][:host]) ? true : false
      rescue StandardError
        ups[i] = false
      end
    end.each { |thread| thread.join(PROBE_TIMEOUT + 1) }
    targets.each_with_index.map { |target, i| target.merge(up: ups[i]) }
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
