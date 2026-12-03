module Admin
  class DashboardController < BaseController
    DAU_DAYS = 14

    def show
      load_numbers
      # What waits for a decision is the submitted ships, never projects: a project only waits while it has a ship waiting (at most one, the
      # one-open-ship index). One live query, split by the project's review state so the card can say how many are on flagged projects.
      waiting = Ship.waiting.joins(:project).group("projects.review_status").count
      @pending_ships = waiting.values.sum
      @pending_flagged = waiting.fetch("flagged", 0)
      @oldest_waiting_at = Ship.waiting.minimum(:submitted_at) if @pending_ships.positive?
      # Flags are standing staff notes about a project (shown on its ships' review pages), so every flagged project counts, shipped or not.
      @flagged_projects = Project.where(review_status: "flagged").count
      # The boss chain tile: the live boss and what is missing from the pools (each gap has a fallback, so these are nudges, not errors).
      @live_boss = Bosses::Current.live
      @boss_hp_left = Bosses::BossMath.to_hp(Bosses::BossMath.remaining(Bosses::Damage.for(@live_boss), @live_boss.hp_seconds)) if @live_boss
      @boss_images_enabled = BossImage.eligible.count
      @boss_names_total = BossName.count
      # The survey card's red dot (the Airtable push has refused or doubtful answers, or is stopped). Not read while the flag is off.
      @nps_airtable_attention = Features.enabled?(:nps) && Nps::AdminSummary.airtable_attention?
    end

    private

    # Daily active people for the top of the page: one grouped query over the last DAU_DAYS dates (AdminMetrics.daily_active, the
    # same definition and exclusions as /admin/metrics; not AdminMetrics.call, which also runs the funnel and dropout queries). The headline tiles
    # and the trend are the 15-minutes-of-Hackatime-time number; the same rows carry the two secondary figures (visited, active either way).
    # They and the AdminStats tables come through AdminCache (at most AdminCache::TTL old, worked out once for every tab; the page says when); the
    # counts staff act on (ships waiting, orders, reviews) are read live in `show`. Today, yesterday and the trend are Eastern dates (AdminClock); the
    # cache key carries the zone and the Eastern date (v2: a v1 entry was worked out on the UTC date and must never be read back).
    def load_numbers
      today = AdminClock.today
      config = AdminMetrics::Config.current
      @dau_min_coded_seconds = config.dau_min_coded_seconds
      @dau_either_min_coded_seconds = config.dau_either_min_coded_seconds
      entry = AdminCache.fetch("admin-dashboard/v2/#{config.dau_time_zone}/#{today.iso8601}/#{@dau_min_coded_seconds}/#{@dau_either_min_coded_seconds}") do
        { dau_days: AdminMetrics.daily_active(days: DAU_DAYS, today: today), stats: AdminStats.call(today: today) }
      end
      @numbers_computed_at = entry.computed_at
      @dau_days = entry.value[:dau_days]
      @stats = entry.value[:stats]
      @dau_today = @dau_days.last
      @dau_yesterday = @dau_days[-2]
      @dau_week_ago = @dau_days[-8] # the same weekday last week
      @dau_average = @dau_days[-8..-2].sum(&:active_users) / 7.0 # the 7 complete days before today
    end
  end
end
