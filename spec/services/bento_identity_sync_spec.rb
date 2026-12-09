require "rails_helper"
require "tmpdir"

RSpec.describe BentoIdentitySync do
  it "copies newer or equal config files, and warns without overwriting newer runtime files" do
    Dir.mktmpdir do |source|
      Dir.mktmpdir do |runtime|
        source_path = File.join(source, "bento-system.txt")
        runtime_path = File.join(runtime, "bento-system.txt")
        File.write(source_path, "canonical")
        File.write(runtime_path, "older")
        File.utime(Time.current.to_time - 60, Time.current.to_time - 60, runtime_path)

        copied = described_class.call(source_dir: source, runtime_dir: runtime)
        expect(copied[:copied]).to eq([ "bento-system.txt" ])
        expect(File.read(runtime_path)).to eq("canonical")

        unchanged = described_class.call(source_dir: source, runtime_dir: runtime)
        expect(unchanged[:unchanged]).to eq([ "bento-system.txt" ])

        File.write(source_path, "newer config")
        File.write(runtime_path, "newer runtime")
        File.utime(Time.current.to_time - 120, Time.current.to_time - 120, source_path)
        File.utime(Time.current.to_time, Time.current.to_time, runtime_path)

        warned = described_class.call(source_dir: source, runtime_dir: runtime)
        expect(warned[:warnings]).to eq([ "bento-system.txt" ])
        expect(File.read(runtime_path)).to eq("newer runtime")
      end
    end
  end
end
