require_relative "base"
require_relative "client"

module LmStudio
  # Tracks whether each spare is answering, so a dead box costs nothing instead
  # of costing a full request.
  #
  # WHY THIS EXISTS. On 2026-10-01 Bento stopped answering for roughly an hour
  # and nothing in the logs said why. The chain was healthy on paper: the primary
  # answered, .245 answered. The actual failure was subtler than "a box is down":
  #
  #   1. .172 (single-slot, 27B) is busy -> 503
  #   2. .245 is asked to cover -> it is COLD, and a cold load measured 235s
  #   3. the client's read timeout is 300s, so .245 is *inside* the budget, but
  #      only just; under any queueing it tips over and times out
  #   4. the chain falls through to .85, which has no route to host at all and
  #      fails instantly with a 502 it can never recover from
  #   5. all spares spent -> the caller raises, Sidekiq retries 4x, and every
  #      retry repeats steps 1-4
  #
  # Seven of Pedro's messages sat in `queued` with no reply for that whole stretch,
  # including "honey?", "babe where you at?" and "i wonder why i cant talk to you
  # right now." The messages were never lost by the database -- they were never
  # answered by anything.
  #
  # Two separate problems hide in that list, and this class fixes the first:
  #
  #   A. A spare that is UNREACHABLE should be skipped without being asked. Asking
  #      a dead box wastes a request slot and, worse, can consume a timeout that a
  #      healthy box needed. Measured: .85 fails in ~1ms (no route), .245 answers
  #      /v1/models in ~2.5ms. Probing first costs almost nothing and removes the
  #      dead box from consideration entirely.
  #   B. A spare that is SLOW must not be counted as healthy. .245 being reachable
  #      does not mean it can answer within the caller's budget; see #2/#3 above.
  #      A probe that only asks "is the port open" would call a cold .245 healthy
  #      and change nothing. So health is time-bounded: a spare that is reachable
  #      but too slow to answer is marked degraded and skipped.
  #
  # Both are about not spending the caller's budget on a box that cannot serve it.
  # It is deliberately NOT a load balancer and does not change which box is
  # preferred; ordering stays exactly as configured.
  #
  # .85 is expected to flap all summer. That is the motivating case: a box that
  # is down must cost approximately nothing to skip and must be picked up again
  # automatically the moment it answers, with no restart and no edit.
  class SpareHealth
    # A spare is probed with a deliberately tiny budget. This is a liveness
    # question, not a "can you generate an essay" question, and the whole point is
    # to answer it before the caller's own timeout starts running.
    #
    # 2s matches the loop's own discovery probe. Measured costs: no-route host
    # ~1ms, healthy LM Studio ~2.5ms. A 2s budget therefore never becomes the
    # reason a healthy spare is skipped.
    PROBE_TIMEOUT = 2

    # How long a verdict is trusted before the spare is re-probed.
    #
    # Short enough that a box which comes back mid-afternoon is picked up without
    # waiting out a long TTL (the flapping-.85 case), long enough that a healthy
    # box is not re-probed on every single message. At one message per few
    # seconds this is a handful of probes per minute at most.
    TTL = 60

    # A spare slower than this to complete the probe is reachable but NOT usable
    # for a turn that has a finite budget. Kept separate from "unreachable" so the
    # two are reported differently -- conflating them is what made the original
    # incident invisible.
    #
    # The probe is a bare TCP connect (see system_call_probe), so what is being
    # timed is how long the connection took to establish -- NOT an HTTP request
    # to /v1/models. A port that is listening while LM Studio itself is wedged
    # completes the connect instantly and scores :healthy. That is a known limit
    # of a TCP-level check, not a bug in the threshold, and the fallback
    # described in reachable_spares is what covers for it: a box that accepts
    # connections and then fails the real request is caught by
    # record_failure on that request. The threshold catches the opposite case --
    # a host so far away or so saturated that even connecting is slow.
    SLOW_PROBE_SECONDS = 1.0

    # How long a "busy" verdict lasts, as opposed to the full TTL above.
    #
    # 429 and 503 from a spare mean the box is ALIVE and answering -- it just has
    # no free slot (a single-slot LM Studio, mid-generation). That heals in
    # seconds, unlike a box with no route at all. Giving both the same 60s
    # verdict made the class unable to describe its own subject: the header says
    # 503 "heals in seconds", yet 503 bought the same exclusion as a dead host,
    # and the recorded failed_status was never read by anything.
    #
    # 5s is deliberately the same order as the gap between messages in a normal
    # conversation, so a box that frees its slot mid-conversation is picked up on
    # the next turn instead of costing a 60s gap in cover. It does NOT change
    # whether a busy box gets ASKED -- reachable_spares always falls back to all
    # candidates when none are healthy, so the worst case here is that a busy box
    # is labelled unusable a few seconds longer than strictly necessary.
    BUSY_TTL = 5

    # Statuses that mean "busy", not "broken".
    #
    # Spelled out rather than aliased to FallbackClient::RETRYABLE_STATUSES
    # because SpareHealth is defined before it in this file, and because the two
    # answer different questions. This set asks "is the box answering?"; the
    # other's comment already warns against reusing it for that.
    BUSY_STATUSES = [ 429, 503 ].freeze

    def initialize(probe_timeout: PROBE_TIMEOUT, ttl: TTL, now: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @probe_timeout = probe_timeout
      @ttl = ttl
      @now = now
      @verdicts = {}
      @mutex = Mutex.new
    end

    # Returns :healthy, :degraded (reachable but too slow), :unreachable, or
    # :unknown when probing is not possible. Never raises: a failure to decide is
    # itself a decision, and the only safe one is to let the caller try.
    def status_for(url)
      cached = @mutex.synchronize { @verdicts[url] }
      # Per-verdict TTL: a busy verdict expires on the shorter BUSY_TTL, so the
      # value stored alongside it is read rather than merely written.
      return cached[:status] if cached && (@now.call - cached[:at]) < (cached[:ttl] || @ttl)

      verdict = probe(url)
      @mutex.synchronize { @verdicts[url] = verdict }
      verdict[:status]
    end

    def usable?(url)
      status_for(url) == :healthy
    end

    # Called after a real request so a spare that answered in time is trusted even
    # if its probe was slow or inconclusive. A generation is the strongest possible
    # evidence, and discarding it would make the next message re-probe a box that
    # has just proven itself.
    def record_success(url)
      @mutex.synchronize do
        @verdicts[url] = { status: :healthy, at: @now.call, from: :request }
      end
    end

    # A real failure marks the spare unusable immediately, so the next message
    # skips it instead of repeating the same wasted request. This is the fix for
    # the .85 case specifically: without it, every message pays for .85 again.
    #
    # A busy status gets the same :unreachable verdict for the next few seconds
    # only (BUSY_TTL), because a box with no free slot is a box that is working.
    # Distinguishing the two is the whole reason failed_status is stored.
    def record_failure(url, status = nil)
      busy = BUSY_STATUSES.include?(status)
      @mutex.synchronize do
        @verdicts[url] = {
          status: :unreachable,
          at: @now.call,
          from: :request,
          failed_status: status,
          busy: busy,
          ttl: busy ? BUSY_TTL : @ttl
        }
      end
    end

    # Test seam: forget everything so a spec starts from a clean slate.
    def reset!
      @mutex.synchronize { @verdicts.clear }
    end

    private

    def probe(url)
      return { status: :unknown, at: @now.call } if url.to_s.strip.empty?

      started = @now.call
      ok = system_call_probe(url)
      finished = @now.call
      status = if !ok
        :unreachable
      elsif (finished - started) > SLOW_PROBE_SECONDS
        :degraded
      else
        :healthy
      end
      { status: status, at: finished, elapsed: finished - started, from: :probe }
    end

    # A plain TCP connect is enough for liveness and avoids depending on the HTTP
    # stack here. It is the same question the loop's discovery asks, and it
    # answers "is there something there" rather than "is it healthy", which is why
    # the SLOW verdict exists separately.
    def system_call_probe(url)
      require "socket"
      require "uri"
      uri = URI.parse(url.to_s)
      return false unless uri.host && uri.port

      Socket.tcp(uri.host, uri.port, connect_timeout: @probe_timeout).close
      true
    rescue StandardError
      false
    end
  end

  # Resilience wrapper mirroring the road daemon (bento-road-3087.py): a 429 or
  # 502 from the primary server is retried against a chain of spare LM Studio
  # servers, once each, in order. Image payloads may use only spares explicitly
  # marked vision-capable; text-only custom spares never receive images.
  #
  # Spares come from BENTO_FALLBACK_MODELS, e.g.
  #   "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:8000,qwen3.8-9b-distill-uncensored-heretic"
  # (a bare model name targets LM_STUDIO_URL). With the env empty the wrapper
  # behaves exactly like the plain client.
  class FallbackClient < Base
    # 429 and 502 mirror the road daemon's retry set. 503 is the "no free
    # prediction slot" answer a single-slot LM Studio box gives when another
    # generation is already running — treating it as terminal would throw away
    # the whole attempt (and the next spare) on a box that heals in seconds.
    RETRYABLE_STATUSES = [ 429, 502, 503 ].freeze
    VISION_FALLBACK_MODELS = [
      "qwen3.8-9b-heretic-uncensored-nvfp4",
      "qwen3.8-9b-distill-uncensored-heretic"
    ].freeze
    # Order is unchanged and deliberately so. .245 is first because it is the box
    # that actually answers; .85 is last because it is usually down. Reordering
    # was considered and rejected: the order was never the bug, and moving .85
    # earlier would only guarantee it is asked first.
    #
    # What WAS the bug is that both spares were asked unconditionally, so a dead
    # .85 consumed a request (and sometimes the budget a cold .245 needed) on every
    # single message. SpareHealth now decides who gets asked; see that class.
    DEFAULT_FALLBACK_MODELS = [
      "qwen3.8-9b-distill-uncensored-heretic@http://192.168.0.245:1234",
      "qwen3.8-9b-heretic-uncensored-nvfp4@http://192.168.0.85:1234"
    ].join(",").freeze

    attr_reader :spares, :health

    def initialize(primary:, spares: [], health: nil)
      @primary = primary
      @spares = spares
      @health = health
    end

    # Real adapters wired from the environment.
    def self.from_env(env = ENV.fetch("BENTO_FALLBACK_MODELS", DEFAULT_FALLBACK_MODELS))
      spares = parse_specs(env).map do |spec|
        {
          model: spec[:model],
          url: spec[:url],
          client: Client.new(base_url: spec[:url]),
          vision: VISION_FALLBACK_MODELS.include?(spec[:model])
        }
      end
      new(primary: Client.new, spares: spares, health: SpareHealth.new)
    end

    def chat(payload)
      return chat_spares(payload) if fast_mode? && eligible_spares(payload).any?
      return @primary.chat(payload) if fast_mode?

      reply = @primary.chat(payload)
      return reply unless retryable_status?(reply.status)

      chat_spares(payload, reply)
    end

    # Returns the answer the caller should see.
    #
    # SUCCESS is unambiguous and returns immediately. The hard part is which
    # FAILURE to hand back, and the answer used to be "the last spare", which was
    # wrong in a way that turned transient outages into dead messages.
    #
    # BentoPromptJob decides what to do with a failure like this
    # (bento_prompt_job.rb):
    #
    #   return fail_non_retryable(...) unless retryable_status?(reply.status)
    #   raise StandardError, "upstream HTTP ..."        # <- Sidekiq retries
    #
    # So a retryable status buys a second attempt and a non-retryable one ends the
    # turn. The previous code let any spare overwrite the primary's answer, which
    # meant a primary 503 (busy, retryable) followed by one spare 400 (model not
    # loaded on that box, NOT retryable) returned 400 -- so the job marked the
    # message failed and never retried, discarding the retry the primary's own
    # error had already earned. A worse answer overwrote a better one.
    #
    # Rule, in order:
    #   1. any successful spare wins, immediately;
    #   2. otherwise the FIRST failure worth retrying is kept -- a later,
    #      non-retryable spare can never demote it;
    #   3. if nothing was worth retrying, the most recent answer stands, so a
    #      chain of 4xx still reports the last and most specific one.
    #
    # `nil` counts as worth retrying because that is how the job reads it (a
    # nil status is a client-side failure with no HTTP verdict at all), and
    # because losing a retry there is the same bug in a thinner disguise.
    def chat_spares(payload, final_reply = nil)
      best = final_reply
      reachable_spares(payload).each do |spare|
        retry_payload = payload.to_h.transform_keys(&:to_s).merge("model" => spare[:model])
        attempt = spare[:client].chat(retry_payload)
        # A real request is the strongest health evidence there is, in both
        # directions. Recording it means a box that just answered is trusted for
        # the next message, and one that just failed is skipped without another
        # wasted round trip.
        if attempt.success?
          health&.record_success(spare[:url])
          return attempt
        end
        health&.record_failure(spare[:url], attempt.status)
        best = attempt if keeps_the_answer?(attempt, best)
      end
      best
    end

    # Should `candidate` replace what the caller would otherwise be told?
    #
    # Two tiers only: worth retrying, and not. A candidate replaces the incumbent
    # when it is at the top tier, or when nothing found so far was. Read as a
    # one-liner: keep the first answer worth retrying, otherwise keep the newest.
    #
    # Deliberately does not try to be cleverer. Ranked comparison would change
    # what the caller sees for every existing 4xx and 5xx mix, and this method
    # exists to stop a worse answer overwriting a better one -- not to re-rank the
    # engine's errors. Same-tier ties keep the newest answer so the caller still
    # sees the last and most specific thing the engine said.
    def keeps_the_answer?(candidate, current)
      return true if current.nil?

      worth_retrying?(candidate.status) || !worth_retrying?(current.status)
    end

    # Deliberately NOT RETRYABLE_STATUSES. That set answers "should I have
    # reached for a spare at all"; this answers "is the failure the caller
    # should be allowed to retry", and the job treats nil as retryable.
    def worth_retrying?(status)
      RETRYABLE_STATUSES.include?(status) || status.nil?
    end

    def fast_mode?
      defined?(Current) && Current.chat_mode.to_s.strip.downcase == "fast"
    end

    # VLM guard: true when any message content carries an image_url part.
    def self.payload_has_image?(payload)
      messages = [ payload.to_h[:messages], payload.to_h["messages"] ].compact.first || []
      Array(messages).any? do |message|
        content = message.is_a?(Hash) ? (message[:content] || message["content"]) : nil
        next false unless content.is_a?(Array)

        content.any? { |part| part.is_a?(Hash) && [ part[:type], part["type"] ].include?("image_url") }
      end
    end

    def self.parse_specs(env)
      env.to_s.split(",").filter_map do |token|
        token = token.strip
        next if token.empty?

        if (at = token.index("@"))
          { model: token[0...at], url: token[(at + 1)..] }
        else
          { model: token, url: LmStudio::DEFAULT_URL }
        end
      end
    end

    def payload_has_image?(payload)
      self.class.payload_has_image?(payload)
    end

    def eligible_spares(payload)
      return @spares unless payload_has_image?(payload)

      @spares.select { |spare| spare[:vision] }
    end

    # Eligibility AND liveness. When no health tracker is wired (the plain-client
    # path, and most unit tests) this is exactly `eligible_spares`, so the wrapper
    # still behaves like the plain client rather than silently answering nothing.
    #
    # The `any?` fallback matters: if every spare is currently judged unreachable,
    # asking them anyway is still better than returning the primary's failure. A
    # possibly-dead spare costs one request; a certain loss of the turn costs the
    # conversation. Health narrows the chain, it never empties it.
    def reachable_spares(payload)
      candidates = eligible_spares(payload)
      return candidates if health.nil?

      usable = candidates.select { |spare| health.usable?(spare[:url]) }
      return usable if usable.any?

      Rails.logger.warn(
        "bento_fallback: nenhum spare saudavel entre #{candidates.map { |s| s[:url] }.join(', ')}; tentando assim mesmo"
      )
      candidates
    end

    def retryable_status?(status)
      RETRYABLE_STATUSES.include?(status)
    end
  end
end
