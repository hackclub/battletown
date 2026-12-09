require "bigdecimal"

module Dashboard
  # Everything the signed-in home page shows, as plain values and ready-made sentences (no ActiveRecord objects leak
  # into the view, and the view has no rules of its own). Build one per request:
  #
  #   dashboard = Dashboard::Presenter.new(user: current_user)
  #   render "bosses/card", presenter: dashboard.boss
  #
  # `now:` is the instant the page is for; "today" is the user's own local date at that instant. Sections are read
  # lazily and memoised, so a section the page does not ask for costs nothing.
  #
  # Honesty rules baked in: a streak bonus is only ever called "projected" until the day has closed and settled; only
  # the user's own numbers appear here, plus the boss card's community headcount (an aggregate, no names).
  class Presenter
    Today = Data.define(:date, :seconds, :minutes, :goal_minutes, :quick_minutes, :quick_met, :goal_met, :progress_max,
                        :progress_value, :progress_text, :meter_text, :goal_smashed, :quick_text, :bonus_message, :streak_line)

    # One streak card. `state` is :empty, :active, :broken or :frozen. Nil entries mean "show nothing".
    StreakCard = Data.define(:state, :days, :title, :headline, :message, :today_bonus_text, :next_bonus_text, :best_text,
                             :freeze_text, :freeze_ready)

    # The welcome-back banner of the returning-user bonus (feature flag `returning`): shown only while the boost is real.
    ReturningBanner = Data.define(:title, :message, :days_left)

    CoinsPanel = Data.define(:total, :spendable, :total_text, :spendable_text, :show_spendable, :locked, :verification_status, :has_orders)

    ShipSummary = Data.define(:id, :status, :label, :message, :reason, :open)

    ProjectPanel = Data.define(:id, :name, :linked_count, :linked_text, :window_seconds, :window_text, :readiness,
                               :reason, :can_ship, :ship, :details_needed)

    HackatimePanel = Data.define(:state, :title, :message)

    PrizePanel = Data.define(:name, :emoji, :image, :price_coins, :price_text, :hours_text, :balance, :progress_value, :progress_text,
                             :message, :reached, :free)

    HACKATIME_COPY = {
      connected: [ "Connected", "Your coding time counts toward your ships automatically." ],
      needs_reconnect: [ "Needs reconnecting", "Hackatime stopped accepting our access, so your time isn't syncing right now. Connect again to pick up where you left off." ],
      not_connected: [ "Not connected", "Connect Hackatime so your coding time counts toward your ships automatically." ]
    }.freeze

    attr_reader :user, :now

    # `hackatime_options:` is a Hackatime::ProjectNames result the caller already has for this person (the dashboard's auto-link asked for it a
    # moment ago and linked nothing), so the page asks Hackatime once instead of twice. Without it the list is asked for when the page needs it.
    # `fresh_commits:` makes the last-commit lookup skip GitHub's one-minute cache (the commit-watch poll, CommitsController#poll).
    def initialize(user:, now: Time.current, new_coder: false, hackatime_options: nil, fresh_commits: false)
      @user = user
      @fresh_commits = fresh_commits
      @now = now
      @new_coder = new_coder
      @hackatime_options = hackatime_options
    end

    # The "Want a guide?" pop-up: only for people who said they are new to coding, and only until they choose.
    def guide_offer? = @new_coder && user.guide_choice.blank?

    # The Hackatime projects someone could link, for the list the dashboard shows inline (nothing linked yet). A blocking call to Hackatime
    # (at most 2 seconds), so it is made at most once per page.
    def hackatime_options
      @hackatime_options ||= Hackatime::ProjectNames.for(user, timeout: 2)
    end

    # --- header ---

    def name = user.display_name.presence || "adventurer"

    def today_date = @today_date ||= Hours::Days.today(user, now: now)

    # "Tuesday 11 November"
    def date_text = today_date.strftime("%A %-d %B")

    # --- the boss (what the stage draws) ---

    # There is one live boss for everybody (Bosses::Current.live): no date picks it, and a ship lands on whichever boss was live when it was submitted.
    def boss = @boss ||= Bosses::Presenter.new(user: user, now: now)

    # --- today ---

    def today
      @today ||= build_today
    end

    # --- the top of the page: what to do next, its one bar and the ship button (Dashboard::Stage) ---

    def stage = @stage ||= Stage.for(self)


    # The prize check: how much coding is left for the chosen prize, with today's bonus, and whether they are on pace
    # (Dashboard::PrizePace).
    def prize_pace
      return @prize_pace if defined?(@prize_pace)

      @prize_pace = PrizePace.for(self)
    end

    # The streak bonus (or the welcome-back floor) a day coded today is projected to earn, in basis points (1 bp = 0.01%).
    def active_bonus_bps = @active_bonus_bps ||= projected_bps(streaks.carried_quick + 1, today_date)

    # Nothing counted toward play yet, ever (asked only when something wants it: no part of the page does today, so the page never pays for it).
    def first_run?
      return @first_run if defined?(@first_run)

      @first_run = !HourEntry.counted_toward_play.exists?(user_id: user.id)
    end

    # --- streaks ---

    # The streak multiplier the coin tag shows ("1.09×"): 1 + the bonus a day reaching the 15-minute mark today earns (active_bonus_bps: Game::BonusRamp
    # for that streak day, with the welcome-back floor), rounded to 2 decimals. Nil (no chip) with no streak running, and while the streak is only held by
    # the freeze (the last day was frozen, which earned nothing) until today reaches the mark. Read from data the page has already loaded: no query.
    def streak_multiplier
      return @streak_multiplier if defined?(@streak_multiplier)

      snap = streaks
      running = snap.quick_days.positive? && (snap.quick_today_met || !snap.last_day_frozen)
      bps = active_bonus_bps
      @streak_multiplier = running && bps.positive? ? format("%.2f×", Rational(10_000 + bps, 10_000).round(2)) : nil
    end

    # --- the earning boosts (Dashboard::Boosts): the earning line under the coin tag and its pop-up ---

    # Whether the boosts UI is on (flag `earning_boosts`). Off: the dashboard is the old one, with the streak multiplier chip.
    def boosts_enabled? = Features.enabled?(:earning_boosts)

    def boosts = @boosts ||= Boosts.new(self)

    # The settled-plus-live streak picture, and the streak bonus a day with this streak day is projected to earn on this date (the ramp with the
    # welcome-back floor). Read by Boosts, so the earning line and the streak card use the very numbers the payout does.
    def streak_snapshot = streaks

    def projected_streak_bps(streak_day, date) = projected_bps(streak_day, date)

    # The paces "Change goal" can offer (the same as its pop-up, onboardings/_pace_frame): onboarding's choices for the chosen prize
    # (Onboarding::DailyTime.offered_paces) and the player's own pace. Read from the prize catalogue the page has already loaded: no query.
    def pace_choices
      @pace_choices ||= begin
        chosen = Prize.find(user.prize_key) if user.prize_key.present?
        (Onboarding::DailyTime.offered_paces(chosen&.hours) + [ user.pace_minutes ]).compact.uniq.sort
      end
    end

    # Whether there is anything to change: two paces or more to choose from. With one (theirs) the Change goal link is not shown.
    def pace_changeable? = pace_choices.size > 1

    # Whether the band shows today's goal bar (dashboard/_goal): only when no step does (a project short of hours, with Hackatime connected).
    def goal_bar? = !stage.cta.in?(%i[link ship continue view guide commit done fix rejected]) && hackatime_connect_step.nil?

    # The one-line warning about the lower rate past the deflation threshold (Game::Config: hours past it in one ship earn the deflated rate).
    # It starts an hour before the threshold, while there is still time to ship, and counts the active project's unshipped coding time
    # (the ship window, the same number the Ship page uses). Nil below that, and with no project. Every number comes from the config.
    def deflation_line
      return unless project

      config = Game::Config.current
      limit = config.deflation_after_seconds
      return if project.window_seconds < limit - 3600

      hours = limit / 3600
      if project.window_seconds > limit
        "Past #{hours}h: each hour from here earns #{config.deflated_coins_per_hour} coins instead of #{config.coins_per_hour}."
      else
        "Ship before #{hours}h: hours past #{hours} earn #{config.deflated_coins_per_hour} coins an hour instead of #{config.coins_per_hour}."
      end
    end

    def quick_streak = @quick_streak ||= build_quick_streak

    def goal_streak = @goal_streak ||= build_goal_streak

    # --- the weekly merch track (flag `merch_track`; nil while it is off or when no week has an item to show) ---

    def merch_track
      return unless Features.enabled?(:merch_track)
      return @merch_track if defined?(@merch_track)

      @merch_track = MerchTrack::Panel.for(user, today: today_date, now: now)
    end

    # --- the returning-user bonus (nil unless the `returning` flag is on and the boost is live today) ---

    def returning_banner
      return @returning_banner if defined?(@returning_banner)

      @returning_banner = build_returning_banner
    end

    # --- coins ---

    # The balance as the dashboard's coin plate shows it ("0 coins", "1 coin", "1,240 coins"): one SUM over the user's own ledger,
    # read once per page whoever asks (the plate, the prize panel, the pace check). Always the total, spendable or not.
    def coin_total = @coin_total ||= ::Coins::Balance.total(user)

    def coin_total_text = coins_text(coin_total)

    def coins
      @coins ||= begin
        total = coin_total
        spendable = Shop::Spendable.unlocked?(user) ? total : 0
        CoinsPanel.new(total: total, spendable: spendable, total_text: coins_text(total), spendable_text: coins_text(spendable),
                  show_spendable: spendable != total, locked: Shop::Spendable.locked?(user), verification_status: user.verification_status,
                  has_orders: user.orders.exists?)
      end
    end

    # --- the commit step (Dashboard::Stage reads `commit_progress`; the commit pop-up reads `commit_check`) ---

    # How long the player has coded on the active project since their last commit or "I've committed" press (or their last ship): see Dashboard::CommitProgress.
    # GitHub is only asked when the time since the last press alone is already over the threshold (below it nothing can be due), and not at all when no
    # GitHub app is set up. The page render asks with tight timeouts (it never waits long on GitHub), and a GitHub error is no uncommitted time: the commit
    # step is simply not due until GitHub answers (see build_commit_progress).
    def commit_progress
      return @commit_progress if defined?(@commit_progress)

      @commit_progress = build_commit_progress
    end

    # The full answer for the pop-up: whether GitHub is connected, the project has a repository, and the commits found today. `fresh:` is for "Check again"
    # (normal timeouts); otherwise it is the page render and asks with the tight ones.
    def commit_check(fresh: false)
      return @commit_check if @commit_check && !fresh

      @commit_check = Github::Commits.today(user: user, project: active_project, date: today_date, fresh: fresh, quick: !fresh)
    end

    # True while the dashboard should ask GitHub again by itself (commit-watch): a commit is due, GitHub is connected and the project has a GitHub repository
    # (not the manual "I've committed" mode, not the connect or pick-a-repo steps).
    def commit_watch?
      stage.cta == :commit && Github::Config.enabled? && !manual_commit? && commit_check.status.in?(%i[ok error])
    end

    # True when commits cannot be found for the player, so they say "I've committed" instead: they chose "I don't use GitHub", or the active project's
    # link is to another git host.
    def manual_commit?
      link = active_project&.repo_url
      user.github_opted_out? || (link.present? && !Projects::RepoUrl.github?(link))
    end

    # The player's GitHub repositories for the pop-up's "Pick your repo" step (Github::Repos), asked only while that step is showing, with tight timeouts.
    def repo_choices = @repo_choices ||= Github::Repos.for(user: user, quick: true)

    # --- the active project (nil when the user has none) ---

    def project
      return @project if defined?(@project)

      @project = build_project
    end

    # Whether Hackatime has seen a project of theirs that they could link (the picker's list is not empty). Only asked while nothing is
    # linked yet (it is what decides between "follow a guide" and "link your Hackatime project"), quickly, and never when Hackatime
    # is not connected.
    def hackatime_project_to_link?
      return @hackatime_project_to_link if defined?(@hackatime_project_to_link)

      @hackatime_project_to_link = hackatime_options.names.any?
    end

    # What the player does first when Hackatime has seen no project of theirs: :connect (Hackatime is not connected, or needs reconnecting)
    # or :code (connected, or Hackatime did not answer: set it up in the editor and code a little).
    def hackatime_first_step = hackatime_options.reason == :not_connected ? :connect : :code

    # Whether another project can still be added (a person has up to Project::MAX_PER_USER).
    def can_add_project? = user.projects.count < Project::MAX_PER_USER

    # --- Hackatime ---

    def hackatime
      @hackatime ||= begin
        connection = user.hackatime_connection
        state = if connection.nil? then :not_connected
        elsif connection.reconnect_needed?(now: now) then :needs_reconnect
        else :connected
        end
        HackatimePanel.new(state: state, title: HACKATIME_COPY.fetch(state).first, message: HACKATIME_COPY.fetch(state).last)
      end
    end

    # The "Connect Hackatime" step, for everyone whose time is not syncing, with or without a project linked: :connect (never connected),
    # :reconnect (Hackatime stopped accepting the link) or nil (connected: no step).
    def hackatime_connect_step
      case hackatime.state
      when :not_connected then :connect
      when :needs_reconnect then :reconnect
      end
    end

    # --- the chosen prize (nil when none is chosen) ---

    def prize
      return @prize if defined?(@prize)

      @prize = build_prize
    end

    # Plain text helpers other code (tests) may want.
    def self.minutes_text(minutes) = "#{minutes} #{minutes == 1 ? 'minute' : 'minutes'}"

    def self.days_text(days) = "#{days} #{days == 1 ? 'day' : 'days'}"

    # "5", "7", "8.1" for basis points.
    def self.percent_text(bps) = "#{format('%g', bps / 100.0)}%"

    private

    def config = Game::Config.current

    def streaks = @streaks ||= Streaks.call(user: user, today: today_date, config: config)

    # The welcome-back window that covers today, or the one today would open (nil with the flag off or when none).
    def returning
      return @returning if defined?(@returning)

      @returning = Features.enabled?(:returning) ? Game::ReturningBoost.banner(user, today: today_date, today_met: streaks.quick_today_met) : nil
    end

    # The streak bonus a day with streak day `streak_day` is projected to earn on `date`, with the welcome-back floor.
    def projected_bps(streak_day, date)
      Game::ReturningBoost.floor(Game::BonusRamp.bps(streak_day, config: config), in_window: !!returning&.window&.covers?(date))
    end

    def build_returning_banner
      info = returning
      return unless info&.started

      floor = self.class.percent_text(Game::ReturningBoost.config.floor_bps)
      left = info.days_left
      ReturningBanner.new(title: "Welcome back!", days_left: left,
                          message: "Your streak bonus is boosted for #{left} more #{left == 1 ? 'day' : 'days'}. " \
                                   "On each day you code #{config.quick_seconds / 60} minutes it is at least #{floor}.")
    end

    def coins_text(amount) = "#{ActiveSupport::NumberHelper.number_to_delimited(amount)} #{amount == 1 ? 'coin' : 'coins'}"

    # --- today ---

    def build_today
      snap = streaks
      seconds = snap.today_seconds
      quick_minutes = config.quick_seconds / 60
      # Today's goal is the pace they chose (the same number the prize date is worked out from); the game's own goal only when none is chosen.
      goal_minutes = user.daily_goal_minutes(config: config)
      goal_seconds = goal_minutes * 60
      minutes = seconds / 60
      # The bar and its numbers stop at the goal ("420 of 60" reads like a bug); a day past it gets its own words.
      progress_text = "#{[ minutes, goal_minutes ].min} of #{self.class.minutes_text(goal_minutes)}"
      goal_smashed = minutes > goal_minutes
      Today.new(date: today_date, seconds: seconds, minutes: minutes, goal_minutes: goal_minutes, quick_minutes: quick_minutes,
                quick_met: snap.quick_today_met, goal_met: seconds >= goal_seconds, progress_max: goal_seconds,
                progress_value: [ seconds, goal_seconds ].min, progress_text: progress_text,
                meter_text: goal_smashed ? "Goal smashed! #{self.class.minutes_text(minutes)} today." : "#{progress_text}",
                goal_smashed: goal_smashed,
                quick_text: quick_text(snap, seconds, quick_minutes), bonus_message: bonus_message(snap, quick_minutes),
                streak_line: (cooldown_text(snap) if cooldown_blocking?(snap, seconds)))
    end

    def quick_text(snap, seconds, quick_minutes)
      return "#{quick_minutes}-minute mark reached" if snap.quick_today_met
      return cooldown_text(snap) if cooldown_blocking?(snap, seconds)

      to_go = ((config.quick_seconds - seconds) / 60.0).ceil
      "#{self.class.minutes_text(to_go)} to go for the #{quick_minutes}-minute mark"
    end

    # Today is at the mark but its streak day does not count yet: the cooldown after the last counted day's mark is still running, or the
    # coding after it has not reached the mark. `cooldown_ends_at` formatted in the player's own clock ("4:45am").
    def cooldown_blocking?(snap, seconds) = !snap.quick_today_met && seconds >= config.quick_seconds && snap.cooldown_ends_at.present?

    def cooldown_text(snap)
      ends = snap.cooldown_ends_at.in_time_zone(Hours::Days.zone(user.time_zone))
      return "Next streak day opens at #{ends.strftime('%-l:%M%P')}" if ends > now

      "#{config.quick_seconds / 60} more minutes for today's streak day"
    end

    # The bonus for today is projected from the streak as it stood when today began. It is never final before the
    # day is settled, so the words always say "once the day closes".
    def bonus_message(snap, quick_minutes)
      percent = self.class.percent_text(projected_bps(snap.carried_quick + 1, today_date))
      if snap.quick_today_met
        "You've hit #{quick_minutes} minutes. Today's bonus is on track for #{percent}, confirmed once the day closes."
      elsif cooldown_blocking?(snap, snap.today_seconds)
        "#{cooldown_text(snap)}. Code #{quick_minutes} minutes after that and today's bonus is #{percent} once the day closes."
      elsif snap.carried_quick.positive?
        "Hit #{quick_minutes} minutes to keep your streak: today's bonus is #{percent} once the day closes."
      else
        "Hit #{quick_minutes} minutes to start a streak: today's bonus is #{percent} once the day closes."
      end
    end

    # --- streaks ---

    def build_quick_streak
      snap = streaks
      days = snap.quick_days
      state = if days.positive? then (snap.last_day_frozen && !snap.quick_today_met ? :frozen : :active)
      elsif snap.best_quick.positive? then :broken
      else :empty
      end
      mark = config.quick_seconds / 60
      today_bps = projected_bps(snap.carried_quick + 1, today_date)
      next_bps = projected_bps(snap.carried_quick + 2, today_date + 1)
      StreakCard.new(
        state: state, days: days, title: "#{mark}-minute streak", headline: streak_headline(state, days),
        message: quick_message(state, snap, days, mark, self.class.percent_text(next_bps)),
        today_bonus_text: "Today's bonus: #{self.class.percent_text(today_bps)} once the day closes",
        next_bonus_text: "Next day: #{self.class.percent_text(next_bps)}",
        best_text: (snap.best_quick > days ? "Best: #{self.class.days_text(snap.best_quick)}" : nil),
        freeze_text: freeze_text(snap), freeze_ready: snap.freeze_ready
      )
    end

    def streak_headline(state, days)
      case state
      when :empty then "No streak yet"
      when :broken then "A fresh start"
      else self.class.days_text(days)
      end
    end

    def quick_message(state, snap, days, mark, next_percent)
      case state
      when :empty then "Code for #{mark} minutes to start your streak."
      when :frozen then "Your freeze kept your streak alive. Code #{mark} minutes today to keep it going."
      when :broken then "A fresh start. Your best was #{self.class.days_text(snap.best_quick)}. Code #{mark} minutes today to begin a new streak."
      else
        if snap.quick_today_met
          "Today counts. Come back tomorrow for day #{days + 1}, worth #{next_percent}."
        elsif cooldown_blocking?(snap, snap.today_seconds)
          "#{cooldown_text(snap)}. Code #{mark} minutes after that to reach day #{days + 1}."
        else
          "Code #{mark} minutes today to reach day #{days + 1}."
        end
      end
    end

    def freeze_text(snap)
      if snap.freeze_ready
        "Freeze ready"
      elsif snap.freeze_used_on
        "Freeze used on #{snap.freeze_used_on.strftime('%-d %b')}"
      else
        "Freeze not ready yet"
      end
    end

    def build_goal_streak
      snap = streaks
      days = snap.goal_days
      goal = config.goal_seconds / 60
      state = if days.positive? then :active
      elsif snap.best_goal.positive? then :broken
      else :empty
      end
      message = case state
      when :empty then "Code for #{goal} minutes in one day to start this streak."
      when :broken then "A fresh start. Your best was #{self.class.days_text(snap.best_goal)}. Code #{goal} minutes today to begin again."
      else snap.goal_today_met ? "Today's goal is done. See you tomorrow." : "Code #{goal} minutes today to reach day #{days + 1}."
      end
      StreakCard.new(state: state, days: days, title: "#{goal}-minute daily goal streak", headline: streak_headline(state, days),
                     message: message, today_bonus_text: nil, next_bonus_text: nil,
                     best_text: (snap.best_goal > days ? "Best: #{self.class.days_text(snap.best_goal)}" : nil),
                     freeze_text: nil, freeze_ready: nil)
    end

    # --- project ---

    # How far back the last commit is looked for (a commit older than this is as good as none: the last "I've committed" press or the ship's own window decides).
    COMMIT_LOOKBACK = 30.days

    def build_commit_progress
      return Dashboard::CommitProgress.off unless Github::Config.enabled?

      active = active_project
      return Dashboard::CommitProgress.new(enabled: true, uncommitted_seconds: 0) unless active

      skipped_at = CommitSkip.last_at(user_id: user.id, project_id: active.id)
      # With no "I've committed" press the clock runs from the start of the ship window, which the project panel has already read: no second pass over the ledger.
      raw = skipped_at ? Ships::Window.seconds_after(active, skipped_at) : project.window_seconds
      return Dashboard::CommitProgress.new(enabled: true, uncommitted_seconds: 0) unless raw > Dashboard::CommitProgress::THRESHOLD

      lookup = Github::Commits.since(user: user, project: active, from: now - COMMIT_LOOKBACK, fresh: @fresh_commits, quick: !@fresh_commits)
      # GitHub could not be asked (a timeout, a rate limit, an outage): that is not "no commit", so it must not count as uncommitted time. The step is not due until it answers.
      return Dashboard::CommitProgress.new(enabled: true, uncommitted_seconds: 0) if lookup.status == :error

      committed_at = lookup.commits.first&.dig(:at)
      since = [ skipped_at, (Time.zone.at(committed_at) if committed_at) ].compact.max
      seconds = since == skipped_at ? raw : Ships::Window.seconds_after(active, since)
      Dashboard::CommitProgress.new(enabled: true, uncommitted_seconds: Dashboard::CommitProgress.settle(seconds))
    end

    # The player's active project, read once for the whole dashboard.
    def active_project = defined?(@active_project) ? @active_project : (@active_project = user.active_project)

    def build_project
      active = active_project
      return unless active

      window = Ships::Window.call(active)
      links = window.hackatime_projects # every name linked to the project (the window reads them anyway: no second query)
      recent = active.ships.newest_first.limit(20).to_a # every ship the step could be about (a project holds two open at most)
      latest = recent.first
      open_ships = recent.select(&:open?)
      # The ship the step is about: a rejection closes the project, then a ship sent back that still needs its fix (unless a draft is already started),
      # else the newest. A project can hold two open ships (one waiting and a draft, or two waiting): the draft, or the newer one, is what to continue.
      rejected = Project.decision_ship(recent, "rejected")
      shown = rejected || (Project.decision_ship(recent, "changes_needed") unless open_ships.any?(&:status_draft?)) || latest
      readiness = project_readiness(links, window, open_ships, rejected)
      ProjectPanel.new(id: active.id, name: active.display_name, linked_count: links.size,
                       linked_text: links.empty? ? "No Hackatime project linked yet" : "#{links.size} Hackatime #{links.size == 1 ? 'project' : 'projects'} linked",
                       window_seconds: window.seconds, window_text: window.empty? ? "0 minutes" : duration_text(window.seconds),
                       readiness: readiness, reason: readiness_reason(readiness),
                       can_ship: readiness == :ready, ship: shown && ship_summary(shown),
                       details_needed: active.repo_url.blank?)
    end

    # A waiting ship does not stop the next one: while the hours for another ship are there, the step is to ship them. With nothing to ship yet it stays the
    # waiting ship's step (view it). A draft already started, or two ships waiting, leaves nothing to ship.
    def project_readiness(links, window, open_ships, rejected)
      return :ship_open if open_ships.any?(&:status_draft?) || open_ships.size >= Ship::MAX_OPEN
      return :rejected if rejected

      base = if links.empty? then :no_link
      elsif window.empty? then :no_hours
      else :ready
      end
      open_ships.any? && base != :ready ? :ship_open : base
    end

    def readiness_reason(readiness)
      case readiness
      when :no_link then "Link a Hackatime project to this project first, so we know which of your coding time to ship."
      when :no_hours then "No coded time on this project since your last ship yet. Code on a linked Hackatime project and it shows up here."
      end
    end

    def ship_summary(ship)
      label = ShipsHelper::STATUS_LABELS.fetch(ship.status)
      message = case ship.status
      when "draft" then "You have a draft ship. Continue it when you're ready to send it for review."
      when "submitted" then (wait = Ships::TypicalWait.text) && "Your ship is waiting for review (#{wait}). Keep coding: you can ship again any time." || "Your ship is waiting for review. Keep coding: you can ship again any time."
      when "approved" then "#{hours_text(ship.approved_seconds)} approved, #{coins_text(ship.coin_breakdown[:total])} earned."
      when "changes_needed" then "This ship needs changes before it can be approved."
      when "rejected" then "This ship was rejected, so this project can't be shipped again."
      else "You withdrew this ship. The time you coded is free for your next one."
      end
      ShipSummary.new(id: ship.id, status: ship.status, label: label, message: message,
                      reason: (ship.rejection_reason if ship.sent_back?), open: ship.open?)
    end

    # "2 hours 5 minutes", "less than a minute".
    def duration_text(seconds) = Dashboard::Duration.human([ seconds, 0 ].max)

    # "1 hour", "1.5 hours", "0.25 hours".
    def hours_text(seconds)
      value = (BigDecimal(seconds) / 3600).round(2).to_f
      shown = (value % 1).zero? ? value.to_i : value
      "#{shown} #{shown == 1 ? 'hour' : 'hours'}"
    end

    # --- prize ---

    def build_prize
      chosen = user.prize
      return unless chosen

      balance = coins.total
      if chosen.free_signup? || chosen.coins.zero?
        return PrizePanel.new(name: chosen.name, emoji: chosen.emoji, image: chosen.image, price_coins: 0, price_text: "Free", hours_text: nil, balance: balance,
                              progress_value: 0, progress_text: nil, message: "This one is free: claim it in the armoury.", reached: true, free: true)
      end

      value = [ balance, chosen.coins ].min
      reached = balance >= chosen.coins
      message = if reached
        "You have enough coins for this prize."
      else
        "#{coins_text(chosen.coins - balance)} to go, about #{hours_text_of_coins(chosen.coins - balance)} of approved coding."
      end
      PrizePanel.new(name: chosen.name, emoji: chosen.emoji, image: chosen.image, price_coins: chosen.coins, price_text: coins_text(chosen.coins),
                     hours_text: chosen.hours_text, balance: balance, progress_value: value,
                     progress_text: "#{ActiveSupport::NumberHelper.number_to_delimited(value)} of #{coins_text(chosen.coins)}",
                     message: message, reached: reached, free: false)
    end

    # Coins to approved hours at the plain rate (no streak bonus), one decimal at most, rounded up so it is never
    # promised sooner than it can happen.
    def hours_text_of_coins(coins)
      tenths = (coins * 10r / config.coins_per_hour).ceil
      value = (tenths % 10).zero? ? tenths / 10 : tenths / 10.0
      "#{value} #{value == 1 ? 'hour' : 'hours'}"
    end
  end
end
