module Dashboard
  # What the ship pop-up says when the ship step is next (the bar has reached the ship mark): the project, the time to ship, about what it earns and deals, and the
  # warning about the coins an hour. Built only for that step (Presenter#ship_prompt is nil otherwise).
  #
  #   * `coins` is about what the window earns once approved (Dashboard::ShipEstimate); `hp` is about what it deals the boss (Bosses::Presenter#hp_for), nil with no boss.
  #     Both are estimates, so the view says "about". `hp` is also nil when the window holds time that already hit a boss that has fallen (a changes-needed ship that kept its
  #     place in that kill, Ships::Submit#boss_hit_seconds: those hours go out again and deal no second hit), so the pop-up leaves the card out rather than promise damage that
  #     will not happen (the boss bar's preview leaves such a project out too, Bosses::Preview).
  #   * `warning` is the real deflation line (Presenter#ship_warning, Ships::DeflationNotice), nil when there is none to give.
  #   * `park_key` names this window, for "Not now": the browser remembers it under this key and shows the small Ship button instead of opening the pop-up again. It changes
  #     with the project and with each ship that takes a window, so a new window asks again. Nothing is stored on the server.
  ShipPrompt = Data.define(:project_id, :project_name, :window_text, :coins, :hp, :warning, :first_ship, :park_key) do
    def self.for(presenter)
      project = presenter.project
      return unless project

      new(project_id: project.id, project_name: project.name, window_text: project.window_text, coins: Dashboard::ShipEstimate.coins(presenter),
          hp: hp_for(presenter, project), warning: presenter.ship_warning, first_ship: project.first_ship,
          park_key: "ship-parked:#{project.id}:#{project.last_ship_id || 0}")
    end

    def self.hp_for(presenter, project)
      hp = presenter.boss.hp_for(project.window_seconds)
      hp unless hp && boss_hit_before?(presenter.user, project)
    end
    private_class_method :hp_for

    # The same ships Ships::Submit reads for `boss_hit_seconds` (by Hackatime name, or by project for a legacy ship with none), one read. Whole ships, not days: any overlap hides the card.
    def self.boss_hit_before?(user, project)
      Ship.where(user_id: user.id, status: "changes_needed", boss_counted: true).pluck(:project_id, :hackatime_projects).any? do |project_id, names|
        names.empty? ? project_id == project.id : (names & project.hackatime_names).any?
      end
    end
    private_class_method :boss_hit_before?
  end
end
