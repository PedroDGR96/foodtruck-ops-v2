require "rails_helper"

RSpec.describe BentoStuckMessageSweepJob do
  around do |example|
    @business = FactoryBot.create(:business)
    Tenancy.with_business(@business) { example.run }
  end

  let(:business) { @business }

  # updated_at is backdated too: the reaper reads it as "when did this row last
  # move", so a factory created_at alone still looks fresh.
  def stuck_message(age:)
    message = create(:bento_message, business: business, role: "user",
                                   generation_status: BentoMessage::GENERATION_QUEUED,
                                   created_at: age.ago)
    message.update_column(:updated_at, age.ago)
    message
  end

  describe "the guarantee it exists to provide" do
    # The reaper's whole purpose is that the terminal state does not depend on the
    # worker being alive. This example is that claim, executed.
    it "concludes an abandoned message with no worker involved at all" do
      stuck_message(age: 3.hours)

      result = described_class.perform_now

      expect(result.reaped.size).to eq(1)
      expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_FAILED).count).to eq(1)
    end

    it "reports what it swept" do
      stuck_message(age: 3.hours)
      infos = []
      allow(Rails.logger).to receive(:info) { |message| infos << message.to_s }

      described_class.perform_now

      expect(infos.join("\n")).to match(/bento_reaper: sweep concluido/)
    end

    it "is safe to run repeatedly, converging instead of piling up" do
      stuck_message(age: 3.hours)

      3.times { described_class.perform_now }

      expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_FAILED).count).to eq(1)
    end

    it "leaves healthy in-flight work alone" do
      fresh = stuck_message(age: 1.minute)

      described_class.perform_now

      expect(fresh.reload.generation_status).to eq(BentoMessage::GENERATION_QUEUED)
    end
  end

  describe "queue isolation" do
    # A reaper that queues behind the backlog it is auditing would be useless
    # exactly when it is needed.
    it "runs on its own queue, not behind the generations" do
      expect(described_class.new.queue_name).to eq("maintenance")
    end
  end

  describe "retry policy" do
    # Retrying a sweep is pointless work: the next scheduled run covers the same
    # window. Failing fast is the honest behaviour.
    it "does not retry on failure" do
      expect(described_class.get_sidekiq_options["retry"]).to be(false)
    end

    it "does not raise back to Sidekiq when there is simply nothing to do" do
      expect { described_class.perform_now }.not_to raise_error
    end
  end

  describe "tenancy, which is not optional here" do
    it "enters the tenant block itself when given a business id" do
      expect(Tenancy).to receive(:with_business).with(business.id).and_call_original

      described_class.perform_now(business_ids: business.id)
    end

    it "enters each tenant block when given several ids" do
      other = FactoryBot.create(:business)
      allow(Tenancy).to receive(:with_business).and_call_original

      expect(Tenancy).to receive(:with_business).with(business.id).and_call_original
      expect(Tenancy).to receive(:with_business).with(other.id).and_call_original

      described_class.perform_now(business_ids: [ business.id, other.id ])
    end

    # A scheduled sweep arrives with NO tenant: the Sidekiq middleware only sets one
    # when a job carries a business_id, and a maintenance sweep does not. The first
    # version of this job skipped itself in exactly that case -- it ran live at
    # 02:27, logged "nenhuma empresa no escopo", and reaped nothing. So the correct
    # behaviour is to enumerate every tenant, not to bail.
    it "sweeps every business when no tenant is in scope, which is the scheduled case" do
      neighbour = FactoryBot.create(:business)
      Tenancy.with_business(neighbour) do
        message = create(:bento_message, business: neighbour, role: "user",
                                      generation_status: BentoMessage::GENERATION_QUEUED,
                                      created_at: 4.hours.ago)
        message.update_column(:updated_at, 4.hours.ago)
      end

      Current.set(business: nil) { described_class.perform_now }

      Tenancy.with_business(neighbour) do
        expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_FAILED).count).to eq(1)
      end
    end

    # With a tenant in scope the sweep stays in it. Widening to every tenant is the
    # scheduled case (no tenant), not the request-path case (one tenant) -- sweeping
    # all businesses from inside a request would be a much larger blast radius than
    # the caller asked for.
    it "stays inside the current tenant when one is in scope" do
      neighbour = FactoryBot.create(:business)
      Tenancy.with_business(neighbour) do
        message = create(:bento_message, business: neighbour, role: "user",
                                      generation_status: BentoMessage::GENERATION_QUEUED,
                                      created_at: 5.hours.ago)
        message.update_column(:updated_at, 5.hours.ago)
      end

      described_class.perform_now

      Tenancy.with_business(neighbour) do
        expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_QUEUED).count).to eq(1)
      end
    end

    it "does not raise when a business cannot be swept" do
      neighbour = FactoryBot.create(:business)
      allow(Tenancy).to receive(:with_business).and_call_original
      allow(Tenancy).to receive(:with_business).with(neighbour.id).and_raise(StandardError, "boom")

      expect { described_class.perform_now }.not_to raise_error
    end

    it "keeps sweeping the other tenants when one fails" do
      broken = FactoryBot.create(:business)
      allow(Tenancy).to receive(:with_business).and_call_original
      allow(Tenancy).to receive(:with_business).with(broken.id).and_raise(StandardError, "boom")
      stuck_message(age: 4.hours)

      described_class.perform_now

      expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_FAILED).count).to eq(1)
    end

    it "says which business failed rather than failing silently" do
      broken = FactoryBot.create(:business)
      warnings = []
      allow(Rails.logger).to receive(:warn) { |message| warnings << message.to_s }
      allow(Tenancy).to receive(:with_business).and_call_original
      allow(Tenancy).to receive(:with_business).with(broken.id).and_raise(StandardError, "boom")

      # No tenant in scope, so the sweep enumerates every business -- which is the
      # path that enters the broken one.
      Current.set(business: nil) { described_class.perform_now }

      expect(warnings.join("\n")).to match(/bento_reaper: sweep falhou para business=#{broken.id}/)
    end

    it "still sweeps the current tenant when the caller did not name one" do
      stuck_message(age: 4.hours)

      expect(described_class.perform_now.reaped.size).to eq(1)
    end
  end

  describe "what it will never do" do
    it "never enqueues a generation, because the payload does not exist to replay" do
      stuck_message(age: 4.hours)

      expect { described_class.perform_now }.not_to have_enqueued_job(BentoPromptJob)
    end

    it "never writes into the conversation" do
      stuck_message(age: 4.hours)

      described_class.perform_now

      expect(BentoMessage.where(role: "assistant").count).to eq(0)
    end

    it "never touches another tenant's rows" do
      neighbour = FactoryBot.create(:business)
      Tenancy.with_business(neighbour) do
        create(:bento_message, business: neighbour, role: "user",
                               generation_status: BentoMessage::GENERATION_QUEUED,
                               created_at: 4.hours.ago)
      end

      described_class.perform_now

      Tenancy.with_business(neighbour) do
        expect(BentoMessage.where(generation_status: BentoMessage::GENERATION_QUEUED).count).to eq(1)
      end
    end

    it "never deletes the message he sent" do
      message = stuck_message(age: 4.hours)

      described_class.perform_now

      expect(BentoMessage.where(id: message.id)).to exist
    end
  end

  describe "tolerances" do
    it "accepts a caller that knows its own latency budget" do
      row = stuck_message(age: 90.seconds)

      described_class.perform_now(stuck_after: 60.seconds)

      expect(row.reload.generation_status).to eq(BentoMessage::GENERATION_FAILED)
    end
  end
end
