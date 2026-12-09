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
  # A constant, not a lazily built ivar: the condvar is pure synchronisation
  # plumbing with no per-probe state in it, and a lazily created one is exactly
  # the kind of thing that is nil on the first call after a reset and blows up
  # in the ensure of a leader nobody is waiting for.
  PROBES_CONDITION = ConditionVariable.new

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

  # THE FOURTH LEAK. Same fact as BentoWorld's, reaching a stranger by a
  # different door: this class reads the same host topology out of the same
  # process and publishes it three ways -- the /status endpoint, @tool:status,
  # and, worst, `line`, which is appended to the system block on EVERY request.
  #
  # So a stranger's prompt carried `upstream 3/3`, `! fora
  # qwen3.8-9b-heretic-uncensored-nvfp4` and the absolute self-notes path while
  # BentoWorld was already gated. Gating the class someone pointed at is a guess
  # about where the leak is; the unit is the fact, not the file.
  #
  # `bento?`, not `read_only?`: identity, not permission. A writable stranger is
  # still a stranger, and a writable one is the profile most likely to be given
  # a tool and some context.
  def own_house?
    BentoProfile.bento?(Current.business_id)
  end

  # The /status endpoint payload — machine-readable, same facts as #line.
  def summary(force: false)
    reach = own_house? ? probes(force: force) : []
    gone = down_targets(reach)
    self_notes = BentoSelfNotes.stats
    {
      "build" => BentoBuild::SHA,
      "business" => Current.business&.name.to_s,
      "host" => Current.business&.id.to_s[0, 8],
      "upstream" => reach,
      # "up" is a ratio over a chain the stranger cannot see, so with the chain
      # withheld it would be a bare "3/3" — a fleet size with no fleet. Blank,
      # not zero: 0/0 and 3/3 are both claims, and a claim about someone else's
      # engines is exactly what is being refused here.
      "up" => own_house? ? "#{reach.count { |target| target[:state] == "up" }}/#{reach.size}" : "",
      "missing" => gone.map { |target| "#{target[:model]}@#{target[:host]}" },
      # Reported separately from "missing" on purpose: a missing upstream is a
      # fact about a host, an unasked one is a fact about us, and a consumer
      # that renders them the same way is repeating our uncertainty as fact.
      "unconfirmed" => unknown_targets(reach).map { |target| "#{target[:model]}@#{target[:host]}" },
      "pending" => pending_count,
      "self_notes" => {
        # Surfaced so a misconfigured notes path is visible in the status line
        # Bento herself reads, instead of a calm and completely false zero.
        "missing" => self_notes[:missing],
        # A filesystem location on this host, so it is topology and it is gated
        # like topology. The counts below are measurements of the caller's OWN
        # notes and stay: a status bar that cannot say whether its notes file is
        # misconfigured is the "calm and completely false zero" this key exists
        # to prevent.
        "path" => own_house? ? self_notes[:path] : "",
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
    reach = own_house? ? probes : []
    pending = pending_count
    self_notes = BentoSelfNotes.stats
    gone = down_targets(reach)
    unsure = unknown_targets(reach)
    parts = [ "build #{BentoBuild::SHA}" ]
    # The upstream segment is withheld whole, and the parts that name a host are
    # conditional rather than merely empty -- `! fora ` with nothing after it
    # would be a dangling marker, which is the same shape of lie the zero below
    # used to be.
    parts << "upstream #{reach.count { |target| target[:state] == "up" }}/#{reach.size}" if own_house?
    parts << "! fora #{gone.map { |target| target[:model] }.join(", ")}" if gone.any?
    # The second label, and the reason it exists. `! fora` is a statement
    # about a host. When we could not get an answer, the honest thing on this
    # bar is a question, not a fact: it tells Bento the difference between
    # "that machine is down" and "we did not manage to ask", so she does not
    # build a conclusion on a silence we dressed up as a finding.
    parts << "? sem resposta de #{unsure.map { |target| target[:model] }.join(", ")}" if unsure.any?
    parts << (pending.positive? ? "#{pending} na fila" : "ocioso")
    parts << "crenças #{self_notes[:count]} (#{self_notes[:usage_pct]}% do cap)" if self_notes[:count].positive?
    parts << "stt off" unless stt_enabled?
    parts << "tts off" unless tts_enabled?
    "── #{parts.join(" · ")}"
  end

  def down_targets(reach)
    reach.select { |target| target[:state] == "down" }
  end

  def unknown_targets(reach)
    reach.select { |target| target[:state] == "unknown" }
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

  # Single-flight, and the distinction from "lock" is the whole design.
  #
  # A plain mutex held ACROSS the probe round would be correct and useless: N
  # threads that miss a cold cache would each queue behind the one in front,
  # so a burst of renders would take N x one-timeout instead of one timeout,
  # on the chat render path. That is the stall this file already paid once.
  #
  # So the lock guards cache bookkeeping only and is dropped for the round. The
  # first arrival becomes the leader and broadcasts; the rest park on the
  # condition variable and are handed the leader's result. One round, no queue.
  #
  # A follower waits with a deadline rather than forever: if the leader dies
  # before its ensure (a kill, not an exception we can catch), the follower
  # wakes, finds no fresh cache, and re-elects itself instead of hanging the
  # chat page forever on a promise nobody is going to keep.
  def self.fetch_probes(force:)
    leader = false
    CACHE_MUTEX.synchronize do
      fresh = fresh_probes(force: force)
      if fresh
        return fresh
      elsif @probes_leader
        deadline = monotonic + PROBE_TIMEOUT + 5
        until @probes_cache && !@probes_leader
          remaining = deadline - monotonic
          break if remaining <= 0
          PROBES_CONDITION.wait(CACHE_MUTEX, remaining)
        end
        return @probes_cache if @probes_cache
      else
        @probes_leader = true
        leader = true
      end
    end

    # The lock is NOT held here. This is the whole point.
    value = yield
    CACHE_MUTEX.synchronize do
      @probes_cache = value
      @probes_expires_at = monotonic + CACHE_TTL
    end
    value
  ensure
    if leader
      CACHE_MUTEX.synchronize do
        @probes_leader = false
        PROBES_CONDITION.broadcast
      end
    end
  end

  def self.fresh_probes(force:)
    return nil if force
    return nil unless @probes_cache && @probes_expires_at

    monotonic <= @probes_expires_at ? @probes_cache : nil
  end

  def self.cached_probes(force:)
    CACHE_MUTEX.synchronize { fresh_probes(force: force) }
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

  # The boolean, unchanged. It is what every existing caller and spec depends
  # on, and it is honest for the question it answers: "can I get a 2xx right
  # now?" What it cannot say is WHY not, which is what #probe is for.
  def reachable?(host)
    probe(host)[:state] == "up"
  end

  # Ask one upstream host whether it serves /v1/models, and report HOW the
  # answer was reached, not just whether one came back.
  #
  #   up      -- a 2xx. The host answered.
  #   down    -- a non-2xx, or a refusal we recognise as a refusal. These are
  #              statements BY the host or its socket: something is known.
  #   unknown -- we got no statement. A timeout, an unresolvable name, a crash
  #              in our own prober. The absence of an answer has a cause, and
  #              the cause could be the host, the network, the DNS, or us.
  #
  # The distinction is the whole point. `upstream 1/2 · ! fora mi50` is a claim
  # about the world. If mi50 merely timed out, we did not learn that, and
  # printing the confident version teaches Bento to trust a bar that has
  # overstated itself. She reads this line at prompt time, so a claim she cannot
  # check is worse than a gap: the gap prompts a check.
  def probe(host)
    uri = URI(host)
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = PROBE_TIMEOUT
    http.read_timeout = PROBE_TIMEOUT
    response = http.request(Net::HTTP::Get.new(URI.join(host, "/v1/models")))
    return { state: "up", reason: nil } if response.is_a?(Net::HTTPSuccess)

    { state: "down", reason: "respondeu #{response.code}" }
  rescue Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ECONNRESET
    # A refused connection is a definitive answer from the kernel, not a
    # silence, so this is a real "down" and not an "unknown".
    { state: "down", reason: "ligação recusada" }
  rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error => e
    { state: "unknown", reason: "sem resposta em #{PROBE_TIMEOUT}s (#{e.class})" }
  rescue SocketError => e
    { state: "unknown", reason: "nome não resolve (#{e.message.to_s[0, 80]})" }
  rescue StandardError => e
    # Same rule as the thread rescue in #run_probes: one bad host must not take
    # the chat page down, and must not be reported as a confirmed outage on
    # the strength of our own bug.
    { state: "unknown", reason: "falha ao perguntar (#{e.class})" }
  end

  private

  def probes(force: false)
    self.class.fetch_probes(force: force) { run_probes }
  end

  # Probes run concurrently. PROBE_TIMEOUT is 1.5s per host and this sits on the
  # chat render path, so a fully-down chain used to block the page for
  # 1.5s x (number of upstreams) before anything drew. Concurrently the whole
  # chain costs about one timeout.
  #
  # `results` is pre-filled with "unknown" so a prober that outlives the join
  # degrades to "could not find out" rather than to a confident "down". Under
  # the old boolean that pre-fill was `false`, which meant a thread we stopped
  # waiting for was reported to Bento as a host that is definitely down.
  def run_probes
    targets = probe_targets
    results = Array.new(targets.size) { { state: "unknown", reason: "não respondemos a tempo" } }
    threads = targets.each_index.map do |i|
      # A prober that RAISES must not take the chat page down with it, and must
      # not abandon the threads we have not joined yet. Thread#join re-raises
      # whatever killed the thread, so the rescue has to live inside the thread,
      # not around the join. Every prober is independent, so one dead host
      # reading unknown is a complete and truthful answer.
      Thread.new do
        results[i] = normalize_probe(@prober.call(targets[i][:host]))
      rescue StandardError
        results[i] = { state: "unknown", reason: "falha ao perguntar" }
      end
    end
    # One deadline for the WHOLE round, and `alive?` decides who gets to speak.
    #
    # This used to be `threads.each { |t| t.join(PROBE_TIMEOUT + 1) }`, which
    # hands EACH thread a fresh full timeout. Three hosts that each sleep 1.4s
    # therefore took 4.2s to draw, not 1.4s -- the concurrency fix from before
    # was quietly undone by the join, on the chat render path. Worse, it made
    # the answer depend on join ORDER: the last thread joined was still running
    # at merge time and correctly stayed "unknown", while the earlier ones had
    # finished by then and reported "up" for a chain nobody had waited on.
    # The status bar is a snapshot of a moment, so it gets one deadline, and a
    # host that has not answered by the time the snapshot is taken is reported
    # as unasked rather than being read late.
    deadline = self.class.monotonic + PROBE_TIMEOUT
    threads.each { |thread| thread.join([ deadline - self.class.monotonic, 0 ].max) }
    threads.each(&:kill)
    targets.each_with_index.map { |target, i| publish(target, results[i]) }
  end

  # A prober may answer with a boolean (the long-standing contract, still what
  # every existing spec and the default test simulator pass) or with a full
  # probe hash. Both are accepted so this change is additive rather than a
  # rewrite of every caller.
  def normalize_probe(raw)
    return raw if raw.is_a?(Hash) && raw.key?(:state)
    return { state: "up", reason: nil } if raw == true

    { state: "down", reason: "prober respondeu falso" }
  end

  # Each entry keeps the `up:` boolean it has always carried, alongside the new
  # `state:`. The /v1/chat/status endpoint publishes these hashes as JSON and
  # clients read `upstream[i].up`; dropping it during a change meant to be
  # purely additive turned that field into nil. "up" is now derived from
  # "state", so the two can never disagree, and a boolean consumer keeps working
  # while a state-aware one gets the truth about silences.
  def publish(target, probe)
    target.merge(probe).merge(up: probe[:state] == "up")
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
