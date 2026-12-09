# frozen_string_literal: true

# Runs the stuck-message reaper on a schedule.
#
# This is the piece that guarantees a terminal state exists for every user message,
# independently of whether Sidekiq lived long enough to provide one. See
# BentoStuckMessageReaper for why nothing else can be relied on to do this.
#
# Actuation is intentionally narrow. It writes ONE column pair on rows that have
# provably been abandoned, and it does it only when explicitly asked to. It never
# restarts a container, never enqueues a generation, and never speaks for Bento.
class BentoStuckMessageSweepJob < ApplicationJob
  # Separate queue so a sweep can never sit behind the generations it is meant to
  # audit. Sharing `default` would make the reaper wait for exactly the backlog it
  # exists to conclude.
  queue_as :maintenance

  # No Sidekiq retries: the next scheduled sweep covers the same window, so a
  # retry is duplicate work. Fail fast and let the schedule carry it.
  sidekiq_options retry: false

  def perform(business_ids: nil, stuck_after: BentoStuckMessageReaper::STUCK_AFTER)
    results = sweep(business_ids: business_ids, stuck_after: stuck_after)
    return nil if results.empty?

    Rails.logger.info(
      "bento_reaper: sweep concluido businesses=#{results.flat_map(&:business_ids).size} " \
      "consideradas=#{results.sum(&:considered)} marcadas_failed=#{results.sum { |r| r.reaped.size }}"
    )
    results.last
  end

  private

  # Tenant tables are RLS-protected, so the sweep must run inside a tenant GUC.
  #
  # With no explicit business list it sweeps EVERY business, entering each tenant
  # block in turn. That is the case a scheduled sweep always hits: the Sidekiq
  # server middleware has no tenant to offer a maintenance job (it only sets one
  # when the job carries a business_id), so the first version of this skipped
  # itself on every scheduled run -- caught live at 02:27, where the job ran,
  # logged "nenhuma empresa no escopo", and concluded nothing.
  #
  # `businesses` itself is not RLS-scoped (it is the tenant list, not tenant data),
  # so enumerating it needs no GUC. Every read of a message still does.
  def sweep(business_ids:, stuck_after:)
    if business_ids.is_a?(String)
      [ Tenancy.with_business(business_ids) { run_reaper(stuck_after) } ]
    elsif business_ids.is_a?(Array)
      business_ids.map { |id| Tenancy.with_business(id) { run_reaper(stuck_after) } }
    elsif Current.business_id.present?
      [ run_reaper(stuck_after) ]
    else
      all_businesses(stuck_after)
    end
  end

  # Enumerates tenants and sweeps each inside its own block. A business that cannot
  # be entered is logged and skipped rather than aborting the sweep: one bad tenant
  # must not leave every other tenant's messages unreaped.
  def all_businesses(stuck_after)
    Business.find_each.with_object([]) do |business, results|
      results << Tenancy.with_business(business.id) { run_reaper(stuck_after) }
    rescue StandardError => e
      Rails.logger.warn("bento_reaper: sweep falhou para business=#{business.id}: #{e.class}")
      results
    end
  end

  # Inside a tenant block only. `business_ids` is deliberately not forwarded: the
  # reaper enters a tenant block itself when given a list, and re-entering here
  # would nest savepoints for no reason.
  def run_reaper(stuck_after)
    BentoStuckMessageReaper.new(stuck_after: stuck_after).call
  end
end
