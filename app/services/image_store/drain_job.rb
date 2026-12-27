module ImageStore
  # Deletes pending objects soon after the change that orphaned them. Runs on the in-process queue, so a restart can lose it: that is fine, because
  # the scheduled `r2:drain` is the guarantee and this only makes the common case quick. Never raises.
  class DrainJob < ApplicationJob
    queue_as :default

    def perform
      ImageStore::Deletions.drain(limit: 50)
    rescue StandardError => error
      Rails.logger.error("ImageStore: drain job failed (#{error.class})")
    end
  end
end
