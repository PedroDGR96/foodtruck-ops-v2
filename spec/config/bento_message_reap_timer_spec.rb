require "rails_helper"

# `config/systemd/bento-whisper.service` has a contract spec; these two units had
# none, which made them the only deploy artifacts in the repo that nothing verified.
RSpec.describe "bento-message-reap systemd contract" do
  let(:service) { Rails.root.join("config/systemd/bento-message-reap.service").read }
  let(:timer) { Rails.root.join("config/systemd/bento-message-reap.timer").read }
  let(:rake) { Rails.root.join("lib/tasks/bento.rake").read }
  let(:deployment) { Rails.root.join("docs/DEPLOYMENT.md").read }

  # Assertions run against DIRECTIVES, never against raw file text. Both units
  # explain in prose the mistakes they are avoiding -- `reap[N]`, `append:`,
  # `docker.service` -- and a substring match over the whole file would let that
  # prose satisfy the very assertion meant to forbid it. The first draft of this
  # spec asserted `WorkingDirectory=%h/bentolocal-ops` as a string; it passed
  # while pointing at a directory that does not exist on this box.
  let(:service_directives) { directives(service) }
  let(:timer_directives) { directives(timer) }
  let(:exec_start) do
    service_directives.lines.grep(/\AExecStart=/).first&.sub(/\AExecStart=/, "")&.chomp
  end
  let(:working_directory) { service_directives[/^WorkingDirectory=(.+)$/, 1] }

  def directives(text)
    text.lines.reject { |line| line.strip.start_with?("#", ";") }.join
  end

  # The bug this replaces: the unit said `%h/bentolocal-ops`, which expands to a
  # directory that does not exist on this box -- the checkout is at
  # %h/Desktop/bentolocal-ops. The first draft of this spec asserted that string
  # and passed, which is worse than no test.
  #
  # That fact CANNOT be asserted from here. `%h` is the host user's home, but this
  # suite only ever runs inside a container (Dir.home == /root, checkout
  # bind-mounted at /rails), and CI checks the repo out at a third path entirely.
  # No container- or CI-side assertion can confirm where the checkout lives on the
  # operator's box. So the spec pins what is checkable -- that the path is anchored
  # rather than a bare relative guess -- and the existence check lives on the host,
  # documented in DEPLOYMENT.md.
  it "anchors WorkingDirectory instead of guessing a relative path" do
    expect(working_directory).to be_present
    expect(working_directory).to match(%r{\A(/|%h/)})
  end

  # A bare `docker` works in an interactive shell and fails under systemd, whose
  # user manager has a minimal PATH. Asserting the path is absolute is what
  # catches that. Whether the binary exists is a HOST fact -- docker is not
  # installed inside the app container this suite runs in -- so it is confirmed
  # host-side, alongside WorkingDirectory, and documented in DEPLOYMENT.md.
  it "invokes docker by absolute path, because user units get a minimal PATH" do
    expect(exec_start.split.first).to start_with("/")
  end

  it "sweeps through the existing rake task" do
    expect(rake).to include("task :reap, [ :age_seconds ] => :environment")
    expect(exec_start).to include("bin/rails bento:messages:reap")
  end

  # The whole point of `web`: a failsafe must not depend on the thing it is a
  # failsafe for. If the worker container is down -- one of the precise failures
  # the reaper exists to cover -- `exec worker` fails and no sweep happens.
  it "runs in web, not worker, so a dead worker cannot disable the reaper" do
    expect(exec_start).to include(" exec -T web ")
    expect(exec_start).not_to include("worker")
  end

  # BentoStuckMessageReaper::REASON interpolates STUCK_AFTER, so `reap[7200]`
  # marks rows failed after two hours while the row claims 40 minutes. An
  # installed hand-written unit was found doing exactly that.
  it "reaps on the reaper's own threshold so the reason it stores cannot lie" do
    expect(exec_start).not_to include("[")
    expect(BentoStuckMessageReaper::REASON).to include(BentoStuckMessageReaper::STUCK_AFTER.inspect)
    expect(BentoStuckMessageReaper::STUCK_AFTER).to eq(40.minutes)
  end

  # docker.service is a SYSTEM unit and the --user manager cannot see it, so
  # ordering against it is a no-op that looks like it works.
  it "orders itself after the stack that starts the containers" do
    expect(service_directives).to include("After=bentolocal-ops.service")
    expect(service_directives).to include("Requires=bentolocal-ops.service")
    expect(service_directives).not_to include("docker.service")
  end

  # systemd's append: does not create the parent directory, so the unit fails at
  # exec on any host where nobody pre-created it.
  it "logs to the journal instead of a file systemd would have to create first" do
    expect(service_directives).not_to include("append:")
    expect(service_directives).not_to include("StandardOutput=")
    expect(service_directives).not_to include("StandardError=")
  end

  it "ticks on a fixed 10-minute cadence and catches up after downtime" do
    expect(timer_directives).to include("OnCalendar=*:0/10")
    expect(timer_directives).to include("Persistent=true")
    expect(timer_directives).to include("Unit=bento-message-reap.service")
    expect(timer_directives).to include("WantedBy=timers.target")
  end

  # The sweep is bounded per tenant but walks every business. Without a cap a
  # wedged run overlaps the next tick and leaves two reapers racing.
  it "bounds the run so a stuck sweep cannot overlap the next tick" do
    expect(service_directives).to include("Type=oneshot")
    expect(service_directives).to match(/^TimeoutStartSec=\d+/)
  end

  # An uninstalled unit reaps nothing, and a user unit under Linger=no silently
  # stops. Both failure modes are invisible from the app, so they are pinned here.
  it "documents the install, the journal and the linger dependency" do
    expect(deployment).to include("bento-message-reap.timer")
    expect(deployment).to include("bento-message-reap.service")
    expect(deployment).to include("journalctl --user -u bento-message-reap.service")
    expect(deployment).to include("Linger")
    expect(deployment).to include("systemctl --user enable --now bento-message-reap.timer")
  end
end
