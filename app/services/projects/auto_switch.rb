module Projects
  # Moves the player's active project to the one they just started coding on. Run after a REAL Hackatime sync (HackatimeSyncJob and the
  # hackatime:sync task), never after a file import. It attaches no time to anything: it only decides which project the dashboard follows.
  #
  #   started = Time.current
  #   Hours::Sync.call(user, ...)
  #   Projects::AutoSwitch.safely(user, since: started)   # => the project switched to, or nil
  #
  # The rule: look only at the seconds this sync newly credited (ledger rows recorded since the sync started) for the player's local TODAY,
  # grouped by project through hackatime_links. Only live projects that a rejection has not closed count. If the active project got any
  # of those seconds, nothing changes. Otherwise the project with the most new seconds (at least MIN_SECONDS) becomes active. A player with
  # no active project gets the same treatment.
  #
  # A manual choice holds (User#record_active_choice!): a sync that started before the tap, the first sync that started after it (it only
  # catches up on time coded before the tap) and any sync that ends within HOLD of the tap never switch.
  #
  # The switch is remembered on the user (auto_switched_*) until the player has seen it once (AutoSwitchNotice) or switches by hand.
  module AutoSwitch
    MIN_SECONDS = 60
    HOLD = 10.minutes

    module_function

    # Never raises: a failure here must not break a sync.
    def safely(user, since:, sources: %w[hackatime], now: Time.current)
      call(user, since: since, sources: sources, now: now)
    rescue StandardError => error
      Rails.logger.warn("Projects::AutoSwitch failed (#{error.class})")
      nil
    end

    def call(user, since:, sources: %w[hackatime], now: Time.current)
      return unless user && since

      user.with_lock do
        next if held?(user, since, now)

        gained = new_seconds_by_project(user, since, sources)
        active = user.active_project
        next if active && gained[active.id].to_i.positive?

        target = pick(user, gained.except(active&.id))
        next unless target

        target.make_active!
        user.update_columns(auto_switched_from_project_id: active&.id, auto_switched_to_project_id: target.id, auto_switched_at: now)
        target
      end
    end

    # True while a manual choice holds. The first sync that started after the tap uses up the "unsynced" mark here.
    def held?(user, since, now)
      chosen = user.active_project_chosen_at
      return false unless chosen
      return true if since <= chosen

      if user.active_choice_unsynced
        user.update_columns(active_choice_unsynced: false)
        return true
      end
      now < chosen + HOLD
    end

    # { project id => seconds } credited since `since` for the player's local today, on live projects.
    def new_seconds_by_project(user, since, sources)
      today = Hours::Days.today(user.time_zone)
      by_name = HourEntry.where(user_id: user.id, source: sources, local_date: today).where("recorded_at >= ?", since).where.not(hackatime_project: nil).group(:hackatime_project).sum(:seconds)
      return {} if by_name.empty?

      links = user.hackatime_links.where(hackatime_project: by_name.keys).pluck(:hackatime_project, :project_id)
      links.each_with_object(Hash.new(0)) { |(name, project_id), totals| totals[project_id] += by_name[name] }
    end

    # The live, not-rejected project with the most new seconds (and at least MIN_SECONDS).
    def pick(user, gained)
      candidates = gained.select { |_, seconds| seconds >= MIN_SECONDS }.sort_by { |id, seconds| [ -seconds, id ] }
      return if candidates.empty?

      user.projects.live.where(id: candidates.map(&:first)).index_by(&:id).then do |projects|
        candidates.each do |id, _|
          project = projects[id]
          return project if project && project.rejected_ship.nil?
        end
        nil
      end
    end
  end
end
