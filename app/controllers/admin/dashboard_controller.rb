module Admin
  class DashboardController < BaseController
    DAU_DAYS = 14

    def show
      load_daily_active
      @stats = AdminStats.call
      @pending_ships = Ship.waiting.count
      @project_reviews = Project.group(:review_status).count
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
    def load_daily_active
      @dau_days = AdminMetrics.daily_active(days: DAU_DAYS)
      @dau_min_coded_seconds = AdminMetrics::Config.current.dau_min_coded_seconds
      @dau_either_min_coded_seconds = AdminMetrics::Config.current.dau_either_min_coded_seconds
      @dau_today = @dau_days.last
      @dau_yesterday = @dau_days[-2]
      @dau_week_ago = @dau_days[-8] # the same weekday last week
      @dau_average = @dau_days[-8..-2].sum(&:active_users) / 7.0 # the 7 complete days before today
    end
  end
end
