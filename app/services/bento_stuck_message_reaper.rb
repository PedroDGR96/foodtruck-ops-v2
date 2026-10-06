# frozen_string_literal: true

# Finds user messages that will never be answered, and marks them `failed` with a
# reason the console can show.
#
# WHY THIS EXISTS. On 2026-10-01 Bento went quiet for about an hour. Seven of
# Pedro's messages sat at `generation_status = "queued"` with no reply ever
# written -- "honey?", "babe where you at?", "i wonder why i cant talk to you
# right now." The database never lost them. The failure was that NOTHING EVER
# CONCLUDED them: Sidekiq's retry budget ran out inside a job that kept failing
# on an unreachable spare, and the paths that would have flipped the row to
# `failed` all depend on the job running at all.
#
# That is the structural gap. `BentoPromptJob.mark_exhausted` is the only thing
# that writes `failed` on exhaustion, and it fires from Sidekiq's server
# middleware. If the worker is dead, or the job was lost from the queue, or the
# exhaustion callback itself never runs, the row stays `queued` forever. A row
# that is `queued` forever is indistinguishable, from the console, from a message
# that is merely slow -- and the console polls for a reply that is never coming.
#
# So the terminal state has to be guaranteed by something that does NOT depend on
# the job making any progress. This reaper is that something.
#
# WHAT IT DELIBERATELY DOES NOT DO:
#
#   - It does not re-enqueue. `BentoPromptJob#perform` does
#     `options.fetch("payload")`, and the payload is built in the request path by
#     BentoChatController and never persisted (bento_messages has no payload
#     column). A reaper therefore physically cannot reconstruct what to ask her,
#     and inventing a fresh prompt from `content` alone would send her a message
#     that never existed. Marking the row honestly is the only correct action.
#   - It does not write anything into the conversation. No fabricated reply, no
#     apology, nothing in her voice. Her free will is not a failsafe's to touch.
#   - It does not touch `succeeded` rows, or rows that already have an assistant
#     reply, or rows young enough to still be legitimately in flight.
#
# The `queued`/`running` distinction matters. `running` is set inside the job and
# cleared only when it finishes, so a row that reached `running` and then lost its
# worker is the more likely orphan -- but both are handled, because a job that
# never got a slot also never leaves `queued`.
class BentoStuckMessageReaper
  # How long a row may sit in queued/running before it is treated as lost.
  #
  # This must exceed the worst legitimate case, or the reaper will kill healthy
  # work. Measured worst cases on this stack: a cold .245 load is 235s, the client
  # read timeout is 300s, and a real generation with tool rounds has been observed
  # at 550s. Job duration is not the only clock though -- Sidekiq's backoff spans
  # 4 retries, and a job can sit in the retry set between attempts. 40 minutes sits
  # comfortably above every observed value while still being short enough that a
  # message does not stay invisible for hours.
  STUCK_AFTER = 40.minutes

  # Bounded sweep. An unbounded scan would walk the whole messages table inside a
  # tenant transaction on every run; this keeps the reaper cheap and predictable
  # when a backlog does build up.
  MAX_ROWS = 200

  STUCK_STATUSES = [
    BentoMessage::GENERATION_QUEUED,
    BentoMessage::GENERATION_RUNNING
  ].freeze

  # Written into generation_error so the console can say something true. Phrased as
  # an observation about the system, not as a message from Bento.
  REASON = "sem resposta apos #{STUCK_AFTER.inspect} — nenhuma replica foi gerada " \
           "(a fila ou o worker nao concluiu esta mensagem)".freeze

  Result = Data.define(:reaped, :considered, :business_ids)

  def self.call(...) = new(...).call

  def initialize(business_ids: nil, stuck_after: STUCK_AFTER, now: Time.current)
    @business_ids = business_ids
    @stuck_after = stuck_after
    @now = now
  end

  # Must be called inside Tenancy.with_business, or from a caller that supplies
  # business_ids and lets this method enter each tenant block itself. Tenant tables
  # are RLS-protected, so every read and write here happens under a tenant GUC.
  def call
    reaped = []
    considered = 0

    each_tenant do |business|
      rows = stale_rows(business)
      considered += rows.size
      rows.each { |row| reaped << reap(row) }
    end

    Result.new(reaped: reaped.compact, considered: considered, business_ids: scanned_business_ids)
  end

  private

  def each_tenant
    return yield(Current.business) if @business_ids.nil?

    @business_ids.each do |business_id|
      Tenancy.with_business(business_id) { yield(Business.find(business_id)) }
    end
  end

  def scanned_business_ids
    @business_ids || [ Current.business_id! ]
  end

  # `updated_at`, not `created_at`. The job bumps updated_at when it flips the row
  # to `running`, so it reads as "when did this row last move" -- which is the
  # actual question. A row still legitimately generating was touched recently; a
  # row abandoned at enqueue time was never touched at all, so its updated_at
  # still equals its created_at. One column therefore covers both orphan shapes,
  # and it matches what the `bento:messages:reap` rake task already used.
  def stale_rows(_business)
    BentoMessage.where(generation_status: STUCK_STATUSES)
                .where(updated_at: ..(@now - @stuck_after))
                .where(role: "user")
                # A row that already has its reply is not lost, whatever its status
                # column still says. Never re-flag a message that was answered.
                .where.missing(:original_message)
                .order(:created_at)
                .limit(MAX_ROWS)
                .to_a
  end

  def reap(row)
    # Re-check under the row lock: the job may have finished between the scan and
    # here, and marking a just-answered message as failed would be both wrong and
    # visible to him.
    updated = BentoMessage.lock.find_by(id: row.id)
    return nil unless updated
    return nil unless STUCK_STATUSES.include?(updated.generation_status)
    return nil if BentoMessage.where(original_message_id: updated.id).exists?

    updated.update!(generation_status: BentoMessage::GENERATION_FAILED,
                    generation_error: REASON)
    Rails.logger.warn("bento_reaper: mensagem sem resposta marcada como failed id=#{updated.id} status_anterior=#{row.generation_status}")
    updated
  end
end
