require "rails_helper"

# `config/systemd/bento-whisper.service` has a contract spec; these two units had
# none, which made them the only deploy artifacts in the repo that nothing verified.
RSpec.describe "bento-message-reap systemd contract" do
  let(:service) { Rails.root.join("config/systemd/bento-message-reap.service").read }
  let(:timer) { Rails.root.join("config/systemd/bento-message-reap.timer").read }
  let(:rake) { Rails.root.join("lib/tasks/bento.rake").read }
  let(:deployment) { Rails.root.join("docs/DEPLOYMENT.md").read }
  # The command itself, not the whole file: the prose above it discusses the
  # `reap[N]` mistake on purpose, and must not satisfy or fail this assertion.
  let(:exec_start) { service.lines.grep(/\AExecStart=/).first }

  it "sweeps through the existing rake task, inside the container that has the database" do
    expect(rake).to include("task :reap, [ :age_seconds ] => :environment")
    expect(exec_start).to include("docker compose --profile dev exec -T web")
    expect(exec_start).to include("bin/rails bento:messages:reap")
    expect(service).to include("WorkingDirectory=%h/bentolocal-ops")
    # No TTY exists under systemd, and naming the service survives a force-recreate.
    expect(exec_start).to include(" exec -T ")
    expect(exec_start).to include(" web ")
  end

  # BentoStuckMessageReaper::REASON interpolates STUCK_AFTER, so an ExecStart of
  # `reap[7200]` would mark rows failed after two hours while the row told Pedro
  # they died after 40 minutes. 1f128f4 flagged this as unreconciled; the fix is
  # to not pass the argument, and this locks that.
  it "reaps on the reaper's own threshold so the reason it stores cannot lie" do
    expect(exec_start).not_to include("[")
    expect(BentoStuckMessageReaper::REASON).to include(BentoStuckMessageReaper::STUCK_AFTER.inspect)
    expect(BentoStuckMessageReaper::STUCK_AFTER).to eq(40.minutes)
  end

  it "ticks on a fixed 10-minute cadence and catches up after downtime" do
    expect(timer).to include("OnCalendar=*:0/10")
    expect(timer).to include("Persistent=true")
    expect(timer).to include("Unit=bento-message-reap.service")
    expect(timer).to include("WantedBy=timers.target")
  end

  # The sweep is bounded per tenant but walks every business. Without a cap a
  # wedged run overlaps the next tick and leaves two reapers racing.
  it "bounds the run so a stuck sweep cannot overlap the next tick" do
    expect(service).to include("Type=oneshot")
    expect(service).to match(/^TimeoutStartSec=\d+/)
    expect(service).to include("append:%h/.local/state/bento-reaper/reaper.log")
  end

  # An uninstalled unit reaps nothing, and a user unit under Linger=no silently
  # stops. Both failure modes are invisible from the app, so they are pinned here.
  it "documents the install, the log directory and the linger dependency" do
    expect(deployment).to include("bento-message-reap.timer")
    expect(deployment).to include("bento-message-reap.service")
    expect(deployment).to include("mkdir -p ~/.local/state/bento-reaper")
    expect(deployment).to include("Linger")
    expect(service).to include("WantedBy=default.target")
    expect(timer).to include("WantedBy=timers.target")
  end
end
