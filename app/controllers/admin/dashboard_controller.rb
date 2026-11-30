module Admin
  class DashboardController < BaseController
    def show
      @stats = AdminStats.call
      @pending_ships = Ship.waiting.count
      @project_reviews = Project.group(:review_status).count
      @boss_queue_empty = !Boss.queued.exists? # the next boss spawns the moment the live one falls: nobody queued is worth a warning
      @boss_waiting = Bosses::Spawn.waiting_boss # ...and louder when the live boss has already fallen: the stage is empty right now
    end
  end
end
