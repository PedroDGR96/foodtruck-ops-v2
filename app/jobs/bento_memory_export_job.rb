class BentoMemoryExportJob < ApplicationJob
  def perform(business_id, dir)
    BentoMemoryExporter.call(Business.find(business_id), dir)
  end
end
