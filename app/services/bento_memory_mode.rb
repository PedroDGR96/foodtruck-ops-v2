class BentoMemoryMode
  MODES = %w[static living hybrid].freeze
  DEFAULT = "hybrid"

  class << self
    def path
      return ENV["BENTO_MEMORY_MODE_PATH"] if ENV["BENTO_MEMORY_MODE_PATH"].present?

      BentoRuntimeDir.root.join("memory-mode")
    end

    # Absent or unrecognized values mean the operator never chose a mode, so the
    # agreed default applies. An unreadable file is different: the intended mode
    # is unknown, and silently enabling the beliefs layer would be the wrong
    # surprise — fall back to static (today's behavior) instead.
    def current
      value = File.exist?(path) ? File.read(path).strip : nil
      MODES.include?(value) ? value : DEFAULT
    rescue SystemCallError
      "static"
    end

    def set!(mode)
      raise ArgumentError, "invalid memory mode: #{mode.inspect}" unless MODES.include?(mode)

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#{mode}\n")
      mode
    end
  end
end
