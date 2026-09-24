require "rails_helper"

RSpec.describe BentoTestingSystem do
  it "builds the isolated testing persona" do
    expect(described_class.build).to include("perfil de teste isolado")
    expect(described_class.build).not_to include("Pedro")
    expect(described_class.build).not_to include("Torre")
  end
end
