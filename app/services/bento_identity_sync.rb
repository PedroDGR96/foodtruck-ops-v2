require "fileutils"
require "pathname"

class BentoIdentitySync
  def self.call(source_dir:, runtime_dir:)
    new(source_dir: source_dir, runtime_dir: runtime_dir).call
  end

  def initialize(source_dir:, runtime_dir:)
    @source_dir = Pathname.new(source_dir)
    @runtime_dir = Pathname.new(runtime_dir)
  end

  def call
    result = { copied: [], unchanged: [], warnings: [] }
    @source_dir.glob("*.{txt,md}").sort.each do |source|
      target = @runtime_dir.join(source.basename)
      if !target.exist?
        copy(source, target, result)
      elsif source.read == target.read
        result[:unchanged] << source.basename.to_s
      elsif source.mtime >= target.mtime
        copy(source, target, result)
      else
        result[:warnings] << source.basename.to_s
      end
    end
    result
  end

  private

  def copy(source, target, result)
    @runtime_dir.mkpath
    FileUtils.cp(source, target)
    result[:copied] << source.basename.to_s
  end
end
