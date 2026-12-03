module Admin
  # Read-only engagement metrics (AdminMetrics): aggregate counts and sums, no names, emails or ids. Kept for AdminCache::TTL (the page says when
  # they were worked out), so reloads and extra tabs do not run the all-time queries again.
  class MetricsController < BaseController
    def show
      entry = AdminMetrics.cached
      @metrics = entry.value
      @computed_at = entry.computed_at
      @returning = ReturningMetrics.call if Features.enabled?(:returning)
    end
  end
end
