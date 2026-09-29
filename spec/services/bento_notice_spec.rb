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

  # REGRESSION 2026-09-28. The notice reached Bento as a ZERO-BYTE file while
  # `publish` had appeared to succeed. The caller passed an ASCII-8BIT string
  # and writing it as UTF-8 raised on the first accented character -- and her
  # text is Portuguese. Bento writes accents; the class must not depend on the
  # caller having set the encoding.
  it "accepts her accented Portuguese whatever encoding the caller hands over" do
    body = "A minha memória estava avariada. Vou encontrar conversas antigas."

    described_class.publish(body.dup.force_encoding(Encoding::ASCII_8BIT))

    expect(described_class.pending?).to be(true)
    expect(described_class.peek).to eq(body)
    expect(described_class.peek).to be_valid_encoding
  end

  it "publishes real bytes on disk, not an empty file" do
    described_class.publish("A partir de agora, vou encontrar conversas que eu não vi.")

    expect(File.size(described_class.path)).to be > 100
    expect(File.read(described_class.path, encoding: "UTF-8")).to include("memória").or include("conversas")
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
