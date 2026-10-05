module LmStudio
  DEFAULT_URL = "http://host.docker.internal:8000".freeze
  DEFAULT_MODEL = "qwen3.8-27b-uncensored-hauhaucs-aggressive-mtp".freeze

  # Read timeout for one completion. Raised from 900s on 2026-09-30.
  #
  # 900 was chosen to be generous enough never to cut a long answer. It is also
  # what a *hung* server costs: the primary pinned its GPU at 100% and stopped
  # answering even a two-character prompt, and since the worker has concurrency 2,
  # two stuck generations held every slot for 15 minutes each while messages
  # piled up at generation_status "queued" and replies came back attached to
  # older messages. Observed job durations of 1_647s.
  #
  # A healthy long answer on this box is a few hundred tokens, which is well under
  # a minute at the measured throughput; the reasoning-heavy tail is the only
  # thing that needs real headroom, and that is what BentoPromptJob's own retry
  # budget is for. So the read timeout now cuts early enough for a spare to be
  # tried while the caller is still waiting, instead of parking a slot for a
  # quarter of an hour on a server that will never answer.
  #
  # Raised from 180 to 300 on 2026-10-01, because the token ceiling moved. A
  # 40_000 budget is only useful if the read timeout can outlast it: after the
  # model was reloaded a single-word reply took over a minute, so 180s would
  # kill long answers mid-sentence and hand the caller a fallback reply --
  # reintroducing exactly the truncation the larger budget exists to prevent.
  # 300s still clears a dead primary (the old hang took 1_647s to give up).
  DEFAULT_TIMEOUT = 300

  class Response < Data.define(:status, :body)
    # `to_i` rather than a bare comparison: a nil status means the client got no
    # HTTP verdict at all, which BentoPromptJob#retryable_status? already treats
    # as retryable. Calling `between?` on it raised NoMethodError and took the
    # whole turn down instead. nil.to_i is 0, so such a response is not a success,
    # which is the correct reading.
    def success?
      status.to_i.between?(200, 299)
    end
  end

  class Error < StandardError; end

  class Base
    def chat(_payload)
      raise NotImplementedError
    end
  end
end
