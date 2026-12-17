module Dms
  module Pacing
    # What is true about one player right now, for the decider (section 7 of the proposal). Plain reads of our own tables, each worked out the first time it is asked
    # for. The commit-related numbers ask GitHub (through Dashboard::CommitProgress, cached for a minute) and are only asked when a rule needs them.
    #
    # Words: the SHIP CLOCK is the coding on the active project since its last ship (the dashboard's window); the LINE is where the coin rate starts to fall
    # (game.yml, 5h for a normal ship, 10h for a first one). A SESSION is a run of hourly ledger slices less than `session_gap` apart. The player is ACTIVE when the latest
    # sync showed 5 or more new minutes, IDLE when it showed less after earlier coding, and AWAY after 2 hours of nothing.
    class State
      attr_reader :user, :now, :config, :game

      def initialize(user, now:, config: Config.current, game: Game::Config.current)
        @user = user
        @now = now
        @config = config
        @game = game
      end

      # --- time ---

      def zone = @zone ||= Hours::Days.zone(user.time_zone)

      def local_now = now.in_time_zone(zone)

      def today = @today ||= Hours::Days.today(user.time_zone, now: now)

      def day_start = @day_start ||= local_now.beginning_of_day

      # --- the ship ---

      def presenter = @presenter ||= Dashboard::Presenter.new(user: user, now: now)

      def panel = @panel ||= presenter.project

      def project = user.active_project

      def ship_clock = panel&.window_seconds.to_i

      def first_ship? = panel&.first_ship ? true : false

      def readiness = panel&.readiness

      def can_ship? = readiness == :ready && ship_clock.positive?

      # The dashboard's ship decision for this player, the one the redesigned dashboard reads (Dashboard::NextStep, mode :v2): ship only once the ship clock has reached
      # NextStep::LONG_WINDOW (4h 30m). Never the daily goal. A ship DM is due only while this says :ship, so the DM and the dashboard's ship button cannot disagree.
      # It is the v2 cascade whatever the flag `dashboard_v2` says for the player: the DMs follow the 4h 30m rule for everyone.
      def ship_decision
        @ship_decision ||= Dashboard::NextStep.call(readiness: readiness, ship_status: panel&.ship&.status, window_seconds: ship_clock, uncommitted_seconds: 0,
                                                    goal_seconds: goal_seconds, today_seconds: today_seconds, mode: :v2)
      end

      def ship_due? = ship_decision.ship_due?

      def line = game.deflation_start_for(first_ship?)

      def full_rate_ends = game.deflation_full_for(first_ship?)

      def headroom = line - ship_clock

      def last_ship_id = @last_ship_id ||= Ship.window_taken.where(user_id: user.id).maximum(:id).to_i

      def coins_per_hour = game.coins_per_hour

      # --- commits (these ask GitHub: only when a rule needs them) ---

      def next_step = @next_step ||= Dashboard::NextStep.for_user(user, now: now)

      def uncommitted_seconds = next_step.uncommitted_seconds

      def commit_known? = next_step.commit_known

      def commit_tracked?
        return @commit_tracked if defined?(@commit_tracked)

        @commit_tracked = project ? Dms::CommitShipReminder.automatic_commit_tracking?(user, project, now) : false
      end

      # --- today, goal, streak ---

      def today_seconds = presenter.today.seconds

      def goal_seconds = presenter.today.goal_minutes * 60

      def goal_met? = today_seconds >= goal_seconds

      def streak = @streak ||= Dashboard::Streaks.call(user: user, today: today, config: game)

      def streak_days = streak.carried_quick

      def counted_today? = streak.quick_today_met

      def freeze_ready? = streak.freeze_ready

      # --- sessions ---

      def slices
        @slices ||= HourEntry.where(user_id: user.id, source: "hackatime").where("seconds > 0").where(recorded_at: (now - 30.days)..now)
                             .order(:recorded_at).pluck(:recorded_at, :seconds)
      end

      def last_activity_at = slices.last&.first

      def latest_sync_at = [ user.hackatime_connection&.last_synced_at, last_activity_at ].compact.max

      # Coding the latest sync credited (the ledger rows recorded with it).
      def latest_sync_seconds
        return 0 unless latest_sync_at

        slices.select { |at, _| at >= latest_sync_at - 10.minutes }.sum { |_, seconds| seconds }
      end

      def session_state
        return :away if last_activity_at.nil? || now - last_activity_at >= config.away

        latest_sync_seconds >= config.active_seconds && now - last_activity_at <= config.active_window ? :active : :idle
      end

      def active? = session_state == :active

      def idle? = session_state == :idle

      def away? = session_state == :away

      def sessions
        @sessions ||= slices.slice_when { |a, b| b.first - a.first > config.session_gap }.map do |group|
          { start: group.first.first, finish: group.last.first, seconds: group.sum { |_, seconds| seconds } }
        end
      end

      # The median length of the last 5 sessions, in seconds (the default when there is no history).
      def typical_session_seconds
        lengths = sessions.last(5).map { |session| session[:seconds] }.sort
        return config.default_session.to_i if lengths.empty?

        mid = lengths.size / 2
        lengths.size.odd? ? lengths[mid] : (lengths[mid - 1] + lengths[mid]) / 2
      end

      # The player has just started a new session: the latest sync is the first coding after an away gap.
      def new_session? = active? && sessions.size >= 2 && sessions.last[:start] >= latest_sync_at - 10.minutes - config.session_gap && gap_before_last_session >= config.away

      def gap_before_last_session
        return 0 if sessions.size < 2

        sessions.last[:start] - sessions[-2][:finish]
      end

      def session_start = sessions.last&.dig(:start)

      def first_activity_today_at = @first_activity_today_at ||= slices.map(&:first).find { |at| at >= day_start }

      # --- attention ---

      # A visit to the site started within `window` (a visit is the nearest thing we keep to "looked at the dashboard").
      def visited_within?(window) = AnalyticsVisit.where(user_id: user.id).where(started_at: (now - window)..now).exists?

      # --- messages already sent ---

      def sends = @sends ||= DmSend.counted.joins(:dm_message).includes(:dm_message).where(user_id: user.id).where("#{DmSend::STAMP} > ?", now - 30.days)
                                  .order(Arel.sql("#{DmSend::STAMP} DESC")).to_a

      def last_send_at = sends.map { |send| send.sent_at || send.created_at }.max

      # The latest message that is not the intro and not a folded delight (the comfort gap runs from it).
      def last_spoken_at
        sends.reject { |send| send.dm_message.key == Dms::Intro::KEY || send.host_send_id }.map { |send| send.sent_at || send.created_at }.max
      end

      def level = @level ||= Fatigue.level(user, now: now, config: config)

      def critical_only? = level == :critical_only

      def to_log
        { "ship_clock" => ship_clock, "line" => line, "readiness" => readiness.to_s, "session" => session_state.to_s, "local" => local_now.strftime("%a %H:%M"),
          "level" => level.to_s }
      end
    end
  end
end
