require "rails_helper"
require "tmpdir"

RSpec.describe BentoMemoryMode do
  around do |example|
    begin
      Dir.mktmpdir do |dir|
        @mode_path = File.join(dir, "memory-mode")
        ENV["BENTO_MEMORY_MODE_PATH"] = @mode_path
        example.run
      end
    ensure
      ENV.delete("BENTO_MEMORY_MODE_PATH")
    end
  end

  it "defaults to hybrid when no mode file exists" do
    expect(described_class.current).to eq("hybrid")
  end

  it "falls back to hybrid for an unrecognized value" do
    File.write(@mode_path, "nonsense\n")

    expect(described_class.current).to eq("hybrid")
  end

  it "falls back to hybrid when the mode file cannot be read" do
    ENV["BENTO_MEMORY_MODE_PATH"] = File.dirname(@mode_path)

    expect(described_class.current).to eq("hybrid")
  end

  it "persists a valid mode and reports it" do
    expect(described_class.set!("living")).to eq("living")
    expect(File.read(@mode_path).strip).to eq("living")
    expect(described_class.current).to eq("living")
  end

  it "rejects an invalid mode" do
    expect { described_class.set!("nonsense") }.to raise_error(ArgumentError)
    expect(File.exist?(@mode_path)).to be(false)
  end
end
