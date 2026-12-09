require "rails_helper"

# The queue topology is a correctness property, not a tuning knob. These examples
# exist because the reaper on `default` would be queued behind the very backlog it
# exists to audit, which reinstates the silent-queue failure in a new disguise.
RSpec.describe "sidekiq queue topology" do
  let(:config) { YAML.load_file(Rails.root.join("config/sidekiq.yml")).symbolize_keys }

  it "serves the maintenance queue the reaper runs on" do
    expect(config[:queues]).to include("maintenance")
  end

  it "puts maintenance last, so it never takes a slot ahead of conversation work" do
    expect(config[:queues]).to eq([ "default", "maintenance" ])
  end

  it "still serves the default queue every generation goes to" do
    expect(config[:queues]).to include("default")
  end

  # The boxes are effectively single-slot each. Two workers is what keeps one
  # generation per box at a time; raising it turns a burst into a 429/502 storm.
  it "keeps concurrency at 2 for a single-slot fleet" do
    expect(config[:concurrency]).to eq(2)
  end

  it "runs the sweep job on the maintenance queue it claims" do
    expect(BentoStuckMessageSweepJob.new.queue_name).to eq("maintenance")
  end
end
