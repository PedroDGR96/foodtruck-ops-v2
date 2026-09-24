class BentoMemoryImportJob < ApplicationJob
  def perform(business_id, dir)
    BentoMemoryImporter.call(Business.find(business_id), dir)
  end
end
