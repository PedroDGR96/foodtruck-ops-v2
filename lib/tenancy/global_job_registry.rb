module Tenancy
  class GlobalJobRegistry
    JOB_CLASSES = [ "BentoBlobCleanupJob" ].freeze

    def self.include?(job)
      job_class = job["wrapped"] || job["class"]
      JOB_CLASSES.include?(job_class) || JOB_CLASSES.include?(job_class.to_s)
    end
  end
end
