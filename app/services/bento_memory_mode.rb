class BentoMemoryMode
  MODES = %w[static living hybrid].freeze
  DEFAULT = "hybrid"

  class << self
    def path
      ENV["BENTO_MEMORY_MODE_PATH"] || Rails.root.join("config/bento/memory-mode")
    end

    def current
      value = File.exist?(path) ? File.read(path).strip : nil
      MODES.include?(value) ? value : DEFAULT
    rescue SystemCallError
      DEFAULT
    end

    def set!(mode)
      raise ArgumentError, "invalid memory mode: #{mode.inspect}" unless MODES.include?(mode)

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#{mode}\n")
      mode
    end
  end
end
