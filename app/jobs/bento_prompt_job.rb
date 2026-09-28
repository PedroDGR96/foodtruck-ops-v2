# frozen_string_literal: true

class BentoPromptJob < ApplicationJob
  queue_as :default

  # The shared 27B frequently answers with transient 429/502 ("mi50: at
  # concurrency limit", engine warm-up) or the connection drops mid-stream.
  # Those retries are the whole point of the async hop: a browser socket can no
  # longer die under a prompt, and a busy engine heals itself a moment later.
  # Only when the retries are exhausted does the prompt row flip to `failed`
  # (see sidekiq_retries_exhausted). Permanent upstream errors (4xx) mark the
  # row `failed` right away and complete quietly instead of retrying.
  sidekiq_options retry: 4, dead: false

  sidekiq_retries_exhausted do |job, exception|
      mark_exhausted(job, exception)
    end

    # Fired by Sidekiq after the last retry attempt. The user row was left
    # `running` across the transient failures; now it flips to `failed` so the
    # console can stop polling and surface the reason.
    def self.mark_exhausted(job, exception)
      business_id = job["business_id"]
      # ActiveJob wraps the real arguments in a single leading hash
      # ({"job_class" => ..., "arguments" => [business_id, user_message_id, opts]}),
      # so the message id sits one level deeper for Sidekiq::ActiveJob::Wrapper.
      arguments = job["args"]
      if arguments.is_a?(Array) && arguments[0].is_a?(Hash) && arguments[0]["arguments"].is_a?(Array)
        arguments = arguments[0]["arguments"]
      end
      user_message_id = arguments.is_a?(Array) ? arguments[1] : nil
      return if business_id.blank? || user_message_id.blank?

      Tenancy.with_business(business_id) do
        row = BentoMessage.where(id: user_message_id).first
        next unless row

        row.update!(generation_status: BentoMessage::GENERATION_FAILED,
                    generation_error: exception ? exception.message.to_s[0, 500] : "generation failed after retries")
      end
    end

  # The body runs under Tenancy.with_business even though the Sidekiq server
  # middleware also wraps the job — this keeps the job correct under the test
  # adapter (which skips Sidekiq middleware) and guards RLS on every tenant
  # read/write regardless of caller.
  #
  # Tenancy wraps every block in a requires_new transaction, and Rails rolls a
  # savepoint back when an exception escapes it. So an error raised straight
  # through this block would silently undo the user row's status writes. The
  # rescue below therefore catches inside the tenant block, lets the savepoint
  # release normally (committing `running`/`failed`), and only then re-raises
  # the transient signal for Sidekiq's retry backoff.
  def perform(business_id, user_message_id, options = {})
    retry_signal = nil
    Tenancy.with_business(business_id) do
      run(user_message_id, options)
    rescue StandardError => e
      # Terminal statuses (already succeeded/failed) and permanent upstream
      # refusals complete quietly  — the row is already `failed` when
      # applicable, so Sidekiq must not retry a job with nothing left to do.
      # A row that simply is not committed yet raises inside `run` instead,
      # where Sidekiq's backoff gives the requesting request time to finish.
      retry_signal = e
    end
    raise retry_signal if retry_signal
  end

  private

  def run(user_message_id, options)
    user_message = BentoMessage.where(id: user_message_id).first
    # A missing row here is, in practice, the millisecond window in which the
    # requesting controller's own tenancy transaction (which wraps create!)
    # has not committed yet. Silently completing used to lose the prompt in
    # that window — a user message parked forever in `queued`. Raising makes
    # Sidekiq's backoff re-run the job once the row is committed and visible;
    # a genuinely deleted row simply exhausts the retries and mark_exhausted
    # no-ops on it.
    raise StandardError, "BentoMessage #{user_message_id} ainda não visível (commit em curso) — reprocessar" unless user_message

    return if [ BentoMessage::GENERATION_SUCCEEDED, BentoMessage::GENERATION_FAILED ].include?(user_message.generation_status)

    user_message.update!(generation_status: BentoMessage::GENERATION_RUNNING)

    Current.chat_mode = options["chat_mode"].presence || "smart"
    payload = options.fetch("payload").deep_symbolize_keys

    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(payload)
    reply = run_tool_rounds(payload, reply, read_only: user_message.user&.read_only?)
    process_reply(user_message, reply, payload: payload)
  end

  # When the model asks for tools (@tool:<name> lines at column 0), execute
  # them server-side and let it finish: each round appends the results as a
  # fresh user message and re-calls the engine, bounded by BentoTool::MAX_ROUNDS.
  # Without @tool calls, or once the reply stops asking, the path is untouched.
  # The whole loop stays inside the tenant block, so the tool executions
  # (BentoFile, BentoStatus, BentoSelfNotes) keep their RLS context.
  def run_tool_rounds(payload, reply, read_only: false)
    adapter = LmStudio::Registry.adapter_for(:lm_studio)
    BentoTool::MAX_ROUNDS.times do
      break unless reply.success?

      calls = BentoTool.parse(reply_content(reply))[:calls]
      break if calls.empty?

      calls = calls.first(BentoTool::MAX_TOOLS_PER_REPLY)
      results = calls.map do |call|
        if call[:error]
          BentoTool::Result.failure(call[:name], call[:error])
        elsif read_only && call[:name] == "memory_add"
          BentoTool::Result.failure(call[:name], "sessão somente-leitura não grava memória")
        else
          BentoTool.execute(call[:name], call[:args])
        end
      end
      Rails.logger.info(
        "bento_tool: #{results.size} ferramenta(s): #{results.map { |r| "#{r.name}=#{r.ok ? 'ok' : 'erro'}" }.join(' ')}"
      )
      reply = adapter.chat(tool_follow_up_payload(payload, results))
    end
    reply
  end

  def tool_follow_up_payload(payload, results)
    text = +"### resultados das ferramentas\n"
    results.each do |result|
      text << "\n@#{result.name}:\n"
      text << (result.ok ? result.output.to_s : "FALHA: #{result.error}")
      text << "\n"
    end
    text << "\nNão repitas essas ferramentas; usa os resultados para terminar a tua resposta."
    payload.merge(messages: Array(payload[:messages]) + [ { role: "user", content: text } ])
  end

  def reply_content(reply)
    return "" unless reply.body.is_a?(Hash)

    reply.body.dig("choices", 0, "message", "content").to_s
  end

  # The answer Pedro/Bento actually reads. Deliberately ignores
  # `reasoning_content`: that is private thinking, never the reply.
  def visible_content(reply)
    reply_content(reply).to_s.strip
  end

  def process_reply(user_message, reply, payload: nil)
    if reply.success?
      # A reply can be "successful" and still unusable in two ways:
      #   - nothing visible came back, because the whole budget went to reasoning
      #   - content came back but was cut off, because the budget ran out mid-answer
      # The second case was invisible before: the retry only ever looked for EMPTY
      # content, so a reply chopped mid-sentence shipped as-is. `finish_reason` is
      # the engine telling us the allowance was the reason it stopped.
      #
      # Retry BEFORE persisting. persist_assistant is idempotent and returns the
      # existing row, so persisting a chopped answer first would make its own
      # replacement impossible.
      if truncated_by_budget?(reply) && payload
        retry_reply = retry_with_more_budget(payload)
        if retry_reply&.success? && !truncated_by_budget?(retry_reply)
          # One retry with real headroom is the honest fix; substituting the
          # reasoning text would show Bento's private thinking as her answer.
          return process_reply(user_message, retry_reply)
        end
      end

      assistant = persist_assistant(user_message, reply)
      if assistant.nil?
        # Nothing visible came back — the budget was spent on reasoning.
        retry_reply = retry_with_more_budget(payload) if payload
        return process_reply(user_message, retry_reply) if retry_reply && retry_reply.success?
      end

      # A nil assistant still means no visible answer was ever produced. It is
      # reported as a failure with a reason rather than a silent success, which
      # is what made Bento look like she had gone quiet.
      if assistant.nil?
        return fail_non_retryable(user_message, reply)
      end

      user_message.update!(generation_status: BentoMessage::GENERATION_SUCCEEDED)
      SpeakJob.perform_later(assistant.content) if ENV["TTS_ENABLED"].present?
      return
    end

    return fail_non_retryable(user_message, reply) unless retryable_status?(reply.status)

    raise StandardError, "upstream HTTP #{reply.status}: #{reply.body}"
  end

  # Re-asks the engine once with a much larger budget. Reasoning models emit
  # `reasoning_content` first; when that eats the whole allowance the visible
  # `content` is empty, and when it merely fills it the answer is chopped
  # mid-sentence. The floor sits above DEFAULT_MAX_TOKENS (16_000) so a retry is
  # always a real increase and never a no-op. Returns nil when there is nothing
  # to retry, so the caller keeps the original reply.
  EMPTY_RETRY_BUDGET = 24_000

  # True when the engine stopped because it ran out of allowance rather than
  # because it finished. `finish_reason` is "length" in that case; a clean stop is
  # "stop". Absent or unparseable is treated as NOT truncated, so a change in the
  # engine's response shape can never cause a pointless retry.
  def truncated_by_budget?(reply)
    return false unless reply.body.is_a?(Hash)

    reply.body.dig("choices", 0, "finish_reason") == "length"
  end

  def retry_with_more_budget(payload)
    return nil if payload.blank?

    retry_payload = payload.to_h.deep_dup
    retry_payload[:max_tokens] = [ retry_payload[:max_tokens].to_i, EMPTY_RETRY_BUDGET ].max
    Rails.logger.info("bento_prompt_job: resposta sem conteúdo visível — repetindo com max_tokens=#{retry_payload[:max_tokens]}")
    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(retry_payload)
    visible_content(reply).present? ? reply : nil
  rescue StandardError => e
    Rails.logger.warn("bento_prompt_job: repetição com orçamento maior falhou: #{e.message.to_s[0, 120]}")
    nil
  end

  def fail_non_retryable(user_message, reply)
    reason = if reply.success?
      "resposta vazia do modelo (orçamento de tokens consumido em raciocínio)"
    else
      "upstream HTTP #{reply.status}: #{reply_body_snippet(reply)}"
    end
    user_message.update!(generation_status: BentoMessage::GENERATION_FAILED, generation_error: reason)
  end

  def retryable_status?(status)
    [ 429, 502, 503, nil ].include?(status)
  end

  def reply_body_snippet(reply)
    reply.body.to_s[0, 300]
  end

  def persist_assistant(user_message, reply)
    existing = BentoMessage.where(business: user_message.business,
                                  original_message_id: user_message.id).first
    return existing if existing

    reply_message = reply.body.dig("choices", 0, "message") if reply.body.is_a?(Hash)
    return unless reply_message

    # She has spoken. From here the open memory window is simply a window, and a
    # notice that kept repeating would be a nag in the region of the prompt she
    # reads most carefully. Consuming here -- not at render time -- means a
    # 502 before she answered could not silently swallow it.
    if BentoNotice.consume_on_reply!
      Rails.logger.info("bento_notice: one-shot notice delivered and retired")
    end

    # Leftover @tool markers that were never executed (ran out of rounds) must
    # not reach the console; the kept text is what the reply really said.
    parsed_content = BentoTool.parse(reply_message["content"])
    leftover_calls = parsed_content[:calls]
    tool_stripped = parsed_content[:kept]
    if leftover_calls.any?
      Rails.logger.info(
        "bento_tool: #{leftover_calls.size} chamada(s) de ferramenta sem execução removida(s) da resposta visível"
      )
    end

    if user_message.user&.read_only?
      # Read-only session: the account can see every memory (recall, status,
      # self-notes) through the system block, but nothing it says may write to
      # Bento's notes. Markers are still stripped from the visible reply; the
      # skip is named in the log, never silent.
      parsed_notes = BentoSelfNotes.extract(tool_stripped)
      Rails.logger.info(
        "bento_self_notes: sessão somente-leitura — #{parsed_notes[:entries].size} marcador(es) não gravado(s)"
      )
      content = parsed_notes[:kept].strip
    else
      parsed_notes = BentoSelfNotes.extract(tool_stripped)
      if parsed_notes[:rejected].any?
        Rails.logger.warn(
          "bento_self_notes: #{parsed_notes[:rejected].size} marcador(es) sem texto ignorado(s): " \
          "#{parsed_notes[:rejected].map { |r| "#{r[:kind]}:#{r[:reason]}" }.join(", ")}"
        )
      end
      if parsed_notes[:entries].present?
        batch = BentoSelfNotes.append_all(parsed_notes[:entries])
        # The full truth of the batch — counts, each rejection's reason, and any
        # rotation that moved old lines out of the top layer — goes to the log.
        # Drops are never a silent count; they are named.
        batch.success? ? Rails.logger.info(batch.message) : Rails.logger.warn(batch.message)
      end

      content = parsed_notes[:kept].strip
    end

    # A reasoning model can spend the whole token budget before emitting any
    # visible `content`. The reasoning text is NOT substituted as the answer:
    # it is her private thinking, and showing it as the reply makes the console
    # read like a transcript of her internal monologue. An empty answer is
    # retried with a larger budget instead (see `retry_with_more_budget`),
    # and only a still-empty answer is reported as a failure.
    return if content.blank?

    BentoMessage.create!(
      business: user_message.business,
      role: "assistant",
      content: content,
      reasoning_content: reply_message["reasoning_content"],
      model: reply.body["model"],
      original_message: user_message
    )
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordNotSaved
    # Race with a replayed attempt: idempotency is guaranteed by the partial
    # unique index on original_message_id.
    BentoMessage.where(business: user_message.business,
                       original_message_id: user_message.id).first
  end
end
