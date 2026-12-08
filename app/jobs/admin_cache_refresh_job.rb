# Works out one stale entry of AdminCache in the background, so the request that found it stale was answered from the old one. Never raises:
# a failed refresh leaves the old entry to be served until it expires, and the next request asks again.
class AdminCacheRefreshJob < ApplicationJob
  queue_as :default

  def perform(name, params = {})
    AdminCache.compute(name, params.symbolize_keys)
  rescue StandardError => error
    Rails.logger.warn("AdminCacheRefreshJob #{name} failed (#{error.class.name})")
  end
end
