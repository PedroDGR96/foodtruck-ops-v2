class BentoMemoryCompactionJob < ApplicationJob
  def perform(business_id)
    business = Business.find(business_id)
    BentoMemoryCompactor.call(business)
  end
end
