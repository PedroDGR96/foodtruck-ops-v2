require_relative "global_job_registry"

module Tenancy
  class SidekiqClientMiddleware
    def call(_worker_class, job, _queue, _redis_pool)
      job["business_id"] ||= Current.business_id unless GlobalJobRegistry.include?(job)
      yield
    end
  end
end
