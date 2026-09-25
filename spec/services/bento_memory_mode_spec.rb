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

  it "falls back to conservative static when the mode file is unreadable" do
    ENV["BENTO_MEMORY_MODE_PATH"] = File.dirname(@mode_path)

    expect(described_class.current).to eq("static")
  end

  it "derives the default path from the runtime dir" do
    ENV.delete("BENTO_MEMORY_MODE_PATH")

    expect(described_class.path).to eq(BentoRuntimeDir.root.join("memory-mode"))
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
