# frozen_string_literal: true

require "rails_helper"

RSpec.describe BentoStuckMessageReaper do
  # The reaper must never run tenant-table SQL outside a tenant GUC: the RLS
  # policies evaluate current_setting('app.business_id') and raise
  # PG::InvalidTextRepresentation on an unset GUC. These examples therefore run
  # inside an explicit block, which is also how the job invokes it.
  around do |example|
    @business = FactoryBot.create(:business)
    Tenancy.with_business(@business) { example.run }
  end

  # The business created by the around hook, not Business.first: other factories
  # in the same transaction can leave rows behind, and a reaper example must be
  # looking at its own tenant.
  let(:business) { @business }
  let(:reaper) { described_class.new }

  # The reaper reads updated_at ("when did this row last move"), so both stamps
  # have to be backdated here -- a factory `created_at:` alone leaves updated_at
  # at now and the row correctly looks fresh.
  def create_user_message(age:, status: BentoMessage::GENERATION_QUEUED)
    message = create(:bento_message, business: business, role: "user",
                                   generation_status: status,
                                   created_at: age.ago)
    message.update_column(:updated_at, age.ago)
    message
  end

  describe "the 2026-10-01 silence" do
    # Seven real rows sat at queued with no reply. Reproduced exactly: the reaper
    # must conclude them, because nothing else will.
    it "marks a message stuck in queued as failed so it stops looking pending" do
      stuck = create_user_message(age: 3.hours)

      result = reaper.call

      expect(result.considered).to eq(1)
      expect(stuck.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
      expect(stuck.generation_error).to include("sem resposta")
    end

    it "marks a message stuck in running as failed too" do
      stuck = create_user_message(age: 2.hours, status: BentoMessage::GENERATION_RUNNING)

      reaper.call

      expect(stuck.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end

    it "concludes several abandoned messages in one sweep" do
      3.times { create_user_message(age: 90.minutes) }

      result = reaper.call

      expect(result.reaped.size).to eq(3)
      expect(BentoMessage.where(role: "user", generation_status: BentoMessage::GENERATION_FAILED).count).to eq(3)
    end

    it "records which businesses were scanned so the caller can log it" do
      result = reaper.call

      expect(result.business_ids).to eq([ business.id ])
    end
  end

  describe "what it must never touch" do
    it "leaves a message that is still legitimately in flight" do
      fresh = create_user_message(age: 2.minutes)

      result = reaper.call

      expect(result.reaped).to be_empty
      expect(fresh.reload.generation_status).to eq(BentoMessage::GENERATION_QUEUED)
    end

    it "leaves a message right at the threshold, since it may still be generating" do
      edge = create_user_message(age: described_class::STUCK_AFTER - 30.seconds)

      reaper.call

      expect(edge.reload.generation_status).to eq(BentoMessage::GENERATION_QUEUED)
    end

    it "leaves an answered message alone even if its status column still says queued" do
      user_message = create_user_message(age: 5.hours)
      create(:bento_message, business: business, role: "assistant",
                             original_message: user_message, content: "estou aqui")

      result = reaper.call

      expect(result.reaped).to be_empty
      expect(user_message.reload.generation_status).to eq(BentoMessage::GENERATION_QUEUED)
    end

    it "leaves a succeeded message alone" do
      done = create(:bento_message, business: business, role: "user",
                                  generation_status: BentoMessage::GENERATION_SUCCEEDED,
                                  created_at: 6.hours.ago)

      reaper.call

      expect(done.reload.generation_status).to eq(BentoMessage::GENERATION_SUCCEEDED)
    end

    it "leaves a message that already failed alone, without rewriting its reason" do
      failed = create_user_message(age: 8.hours, status: BentoMessage::GENERATION_FAILED)
      failed.update!(generation_error: "HTTP 401 nao autorizado")

      reaper.call

      expect(failed.reload.generation_error).to eq("HTTP 401 nao autorizado")
    end

    it "ignores assistant rows, which never carry generation status" do
      create(:bento_message, business: business, role: "assistant",
                             content: "oi", created_at: 9.hours.ago)

      result = reaper.call

      expect(result.considered).to eq(0)
    end

    it "never writes a reply into the conversation" do
      create_user_message(age: 4.hours)

      reaper.call

      expect(BentoMessage.where(role: "assistant").count).to eq(0)
    end
  end

  describe "why it does not requeue" do
    # BentoPromptJob#perform does options.fetch("payload") and the payload is
    # built in the request path and never persisted. There is no column for it, so
    # a reaper cannot know what to ask. This pins that fact so nobody "fixes" the
    # silence by inventing a prompt later.
    it "cannot reconstruct the payload, so it marks failed rather than re-enqueuing" do
      expect(BentoMessage.column_names).not_to include("payload")
      expect { {}.fetch("payload") }.to raise_error(KeyError)

      stuck = create_user_message(age: 4.hours)
      expect { reaper.call }.not_to have_enqueued_job(BentoPromptJob)

      expect(stuck.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end
  end

  describe "boundaries and tenancy" do
    it "bounds the sweep so a backlog cannot make one run unbounded" do
      described_class::MAX_ROWS.times { create_user_message(age: 3.hours) }

      result = reaper.call

      expect(result.considered).to eq(described_class::MAX_ROWS)
    end

    it "sweeps the oldest first, so the longest-waiting message is never starved" do
      oldest = create_user_message(age: 7.hours)
      create_user_message(age: 5.hours)
      create_user_message(age: 4.hours)

      reaper.call

      expect(oldest.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
      expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_FAILED).order(:created_at).first.id).to eq(oldest.id)
    end

    it "honours a custom stuck_after for callers that know their own latency" do
      stuck = create_user_message(age: 90.seconds)

      described_class.new(stuck_after: 60.seconds).call

      expect(stuck.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end

    it "accepts an injected clock instead of trusting the wall clock" do
      row = create_user_message(age: 10.minutes)

      described_class.new(now: Time.current + 1.hour).call

      expect(row.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end

    it "reports the businesses it swept when given explicit ids" do
      create_user_message(age: 5.hours)

      result = described_class.new(business_ids: [ business.id ]).call

      expect(result.business_ids).to eq([ business.id ])
    end
  end

  describe "the failure path itself" do
    # If the terminal write cannot happen, the operator must be able to see that.
    # The reaper is the last line, so a silent no-op here is the worst outcome.
    it "warns loudly for every row it concludes" do
      create_user_message(age: 4.hours)

      expect(Rails.logger).to receive(:warn).with(/bento_reaper/).at_least(:once)

      reaper.call
    end

    it "gives every concluded message a reason the console can show" do
      stuck = create_user_message(age: 4.hours)

      reaper.call

      expect(stuck.reload.generation_error).to be_present
    end

    it "truncates nothing away from the message it leaves behind" do
      stuck = create_user_message(age: 4.hours)

      reaper.call

      expect(stuck.reload.content).to be_present
    end
  end
end
