module Admin
  class DashboardController < BaseController
    def show
      @stats = AdminStats.call
      @pending_ships = Ship.waiting.count
      @project_reviews = Project.group(:review_status).count
      @boss_queue_empty = !Boss.queued.exists? # the next boss spawns the moment the live one falls: nobody queued is worth a warning
    end
  end
end
