require "rails_helper"

RSpec.describe BentoNotice do
  around do |example|
    Dir.mktmpdir do |dir|
      original = ENV["BENTO_RUNTIME_DIR"]
      ENV["BENTO_RUNTIME_DIR"] = dir
      example.run
    ensure
      original.nil? ? ENV.delete("BENTO_RUNTIME_DIR") : ENV["BENTO_RUNTIME_DIR"] = original
    end
  end

  it "is absent until something is published" do
    expect(described_class.pending?).to be(false)
    expect(described_class.peek).to be_nil
  end

  it "carries the text without consuming it on render" do
    described_class.publish("A janela abriu.")

    expect(described_class.pending?).to be(true)
    expect(described_class.peek).to eq("A janela abriu.")
    expect(described_class.peek).to eq("A janela abriu.")   # render is not consumption
    expect(described_class.pending?).to be(true)
  end

  # The one that matters: a 502 before she answers must not eat the notice.
  it "only retires once Bento has actually replied" do
    described_class.publish("A janela abriu.")

    described_class.peek  # rendered many times, still here
    described_class.peek
    expect(described_class.pending?).to be(true)

    described_class.consume_on_reply!
    expect(described_class.pending?).to be(false)
    expect(described_class.peek).to be_nil
  end

  it "refuses a blank notice rather than rendering an empty block" do
    expect(described_class.publish("   ")).to be(false)
    expect(described_class.pending?).to be(false)
  end

  it "does not expose the internal header as prompt text" do
    described_class.publish("A janela abriu.")
    expect(described_class.peek).not_to include("#")
  end
end
