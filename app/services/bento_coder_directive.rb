class BentoCoderDirective
  DIRECTIVE_PATH = Rails.root.join("config/bento/coder-directive.txt")

  def self.content
    @content ||= DIRECTIVE_PATH.read(encoding: "UTF-8").strip.freeze
  end
end
