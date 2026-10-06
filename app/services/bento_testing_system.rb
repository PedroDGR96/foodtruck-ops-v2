class BentoTestingSystem
  PATH = Rails.root.join("config/bento/testing-system.txt")

  def self.build
    PATH.read(encoding: "UTF-8")
  end
end
