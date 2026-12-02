module Admin
  class DashboardController < BaseController
    def show
      @stats = AdminStats.call
      @pending_ships = Ship.waiting.count
      @project_reviews = Project.group(:review_status).count
      # The boss chain tile: the live boss and what is missing from the pools (each gap has a fallback, so these are nudges, not errors).
      @live_boss = Bosses::Current.live
      @boss_hp_left = Bosses::BossMath.to_hp(Bosses::BossMath.remaining(Bosses::Damage.for(@live_boss), @live_boss.hp_seconds)) if @live_boss
      @boss_images_enabled = BossImage.eligible.count
      @boss_names_total = BossName.count
    end
  end
end
