module ImageStore
  # Objects that were put to R2 BEFORE the transaction that may or may not save them (the order is: process, put, commit, so a failed put saves
  # nothing). When the save ends up not using one of them (a validation failure, a rollback, a duplicate) the object is an orphan, and these two
  # methods enqueue it for deletion (a controller's `ensure` calls them). Neither ever raises: the sweeper is the backstop.
  module Staging
    module_function

    # After the save, whichever way it went: enqueues every key that no row points at, and queues a drain. Returns how many it enqueued.
    def finish!(keys)
      keys = Array(keys).compact
      return 0 if keys.empty?

      release(keys - Slots.referenced(keys))
    end

    # Nothing was saved: enqueues all of them.
    def release(keys)
      keys = Array(keys).compact.uniq
      return 0 if keys.empty?

      count = Deletions.enqueue(keys)
      Deletions.drain_later
      count
    rescue StandardError => error
      Rails.logger.error("ImageStore: could not enqueue #{keys.size} staged object(s) for deletion (#{error.class}); the sweeper will find them")
      0
    end
  end
end
