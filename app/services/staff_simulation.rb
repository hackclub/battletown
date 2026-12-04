# Staff only: put coded time on your OWN account to see what players see (the streak, the daily goal, the stage, the sticker unlock, the prize
# pace, the ship page), and take it all back out again. The panel is /admin/users/simulated-time (Admin::SimulatedTimesController): a pop-up
# from the dashboard's gear menu, and a page linked from your own /admin/users/:id. StaffSimulation::Change does the writes.
#
# What the time is: `adjustment` rows in the hours ledger (Hours::Credit, through AdminUsers::SimulatedHours), tagged `created_by`
# "staff:simulation:<your id>" (HourEntry.staff_simulation), with the fixed note "Staff simulation: not real coding time", and an audit row
# per request (time_simulated, simulated_time_removed). The reset writes negative rows with the same tag, per date and Hackatime project, so
# the account nets back to its real time; nothing is ever edited or deleted in the ledger.
#
# What it reaches, and what it never does:
# - your own screens count it like any coding time: dashboard, streak, goal, sticker unlock, prize pace, the ship page's hours;
# - settled streak days are re-settled from the first date it touches (Game::Settle; your own daily_results and welcome-back windows only),
#   so a back-dated fill really shows as a streak, and the reset re-settles them from the real ledger again;
# - nobody else sees it or is paid from it: the boss stage leaves it out (Bosses::Fighters), a crewmate's bonus, Plinko balls and quest goals
#   read the ledger without it, and someone else looking at your profile sees the streak without it (Profiles::Presenter);
# - the live boss never takes damage from it, and it never earns anything real: while you are staff with simulated time on the account a ship
#   can't be SENT FOR REVIEW (Ships::Submit::SimulatedTime; drafts are fine), and neither the free sticker (Shop::ClaimSticker) nor a merch
#   track week (MerchTrack::Claim) can be claimed. Reset first. `blocks?` is that one check;
# - someone who is no longer staff (dropped from ADMIN_HCA_UIDS) with simulated rows left is never blocked: the same check takes the rows out
#   for them (`remove_all!` with no actor, a "system" audit row), and `rake "staff_simulation:reset[user_id]"` does it by hand;
# - staff metrics never count staff (Analytics::Exclusion), so they never count it either.
#
# Two consequences that are not undone by the reset (said on the panel too): re-settling recomputes your settled days from the ledger as it is
# now, so real Hackatime time that arrived late for those days counts from then on (the old rows can't come back); and simulated time counts
# toward the daily cap that clamps real Hackatime credits, so real time cut off by the cap on a simulated day is not credited back.
module StaffSimulation
  # A reset whose row keys were already used (the same form sent again after more time was added): nothing is written.
  class StaleToken < StandardError; end

  # The made-up Hackatime project name linked to your active project when it has no link of its own (so the time counts toward a ship).
  PROJECT_NAME = HackatimeLink::STAFF_SIMULATION_NAME
  # How far back an add may be dated, and the most days one "Fill the last N days" covers.
  MAX_BACK_DAYS = 14
  PRESET_MINUTES = [ 15, 30, 60, 120 ].freeze
  # What the time counts toward: your active project (its first linked Hackatime project, or the made-up one), or nothing (streak and goal only).
  TARGETS = %w[project none].freeze

  module_function

  def created_by_for(user) = "#{HourEntry::STAFF_SIMULATION_PREFIX}#{user.id}"

  # Every simulated row on this person's own account (adds and resets).
  def entries(user) = HourEntry.where(user_id: user.id, created_by: created_by_for(user))

  # The simulated seconds still on the account (0 once reset). One query.
  def net_seconds(user) = [ entries(user).sum(:seconds), 0 ].max

  def active?(user) = net_seconds(user).positive?

  # { [local_date, hackatime_project] => seconds } still simulated, positive only: exactly what a reset takes back out.
  def open_seconds(user) = entries(user).group(:local_date, :hackatime_project).sum(:seconds).select { |_, seconds| seconds.positive? }

  # Before anything with a real-world effect (a ship sent for review, a sticker or merch claim). True when the person is staff with simulated
  # time on the account (the caller refuses: "Remove simulated time first"). Someone with simulated rows who is NOT staff any more is never
  # refused: their rows are taken out here (a system removal). One query when there is nothing simulated.
  def blocks?(user, trigger:)
    return false unless active?(user)
    return true if user.admin?

    remove_all!(user, trigger: trigger)
    false
  end

  # Takes every simulated second back out of this person's account: a negative `adjustment` row per date and Hackatime project with the same
  # tag (so each ship window nets back to its real time), the made-up link removed, the streak days re-settled, and one audit row
  # (simulated_time_removed). `actor` is the staff member doing it (the panel's reset), or nil for the system (someone no longer staff, the
  # rake task). `token` (32 hex) makes the row keys, so the same request twice writes once. No staff check here: callers decide who may.
  # Returns { seconds:, days:, link_removed: }, all zero/false when there was nothing to take out.
  def remove_all!(user, actor: nil, token: SecureRandom.hex(16), trigger: nil)
    user.with_lock do
      open = open_seconds(user)
      removed_link = remove_made_up_link!(user)
      next { seconds: 0, days: 0, link_removed: false } if open.empty? && !removed_link

      open.each do |(day, name), seconds|
        key = "staff_sim:#{Digest::SHA256.hexdigest([ token, 'reset', day, name ].join(':'))[0, 32]}"
        result = Hours::Credit.call(user: user, seconds: -seconds, source: "adjustment", idempotency_key: key, local_date: day, hackatime_project: name,
                                    note: AdminUsers::SimulatedHours::REASON, created_by: created_by_for(user))
        raise StaleToken if result.duplicate?
      end
      first, last = open.keys.map(&:first).minmax
      resettled = first ? resettle!(user, first) : false
      metadata = { entry_count: open.size, seconds: open.values.sum, first_date: first, last_date: last, link_removed: removed_link,
                   resettled: resettled, trigger: trigger }.compact
      if actor
        AdminAudit.record!(actor: actor, action: "simulated_time_removed", subject: user, metadata: metadata)
      else
        AdminAudit.record_system!(action: "simulated_time_removed", subject: user, metadata: metadata)
      end
      { seconds: open.values.sum, days: open.keys.map(&:first).uniq.size, link_removed: removed_link }
    end
  end

  # Whether any day in `dates` still has simulated time on it (for a claim whose qualifying days must be real).
  def simulated_on?(user, dates) = entries(user).where(local_date: dates).group(:local_date).having("SUM(seconds) > 0").exists?

  # The most minutes one add may put on a day: the daily cap (config/game.yml hours.daily_cap_seconds).
  def max_minutes = Hours::Config.current.daily_cap_seconds / 60

  # The earliest date an add may use: MAX_BACK_DAYS back from your today, never before your first counted date.
  def earliest_date(user, today: Hours::Days.today(user)) = [ today - MAX_BACK_DAYS, Hours::Days.first_counted_date(user) ].max

  # The Hackatime project name the time counts toward on your active project: its first linked one, else a made-up PROJECT_NAME link (made,
  # or moved over from another of your projects). nil when you have no active project or the link can't be made (time then counts for the
  # streak and goal only).
  def hackatime_project_for(user)
    project = user.active_project
    return unless project

    first = project.hackatime_links.order(:id).first
    return first.hackatime_project if first

    link = HackatimeLink.find_by(user_id: user.id, hackatime_project: PROJECT_NAME)
    if link
      link.update!(project: project)
    else
      link = project.hackatime_links.create!(user: user, hackatime_project: PROJECT_NAME, link_method: "manual")
    end
    link.hackatime_project
  rescue ActiveRecord::RecordInvalid
    nil
  end

  # The made-up link goes again on reset, unless a ship that counts already covers it (a ship can't be sent with simulated time, so only
  # an older one could).
  def remove_made_up_link!(user)
    link = HackatimeLink.find_by(user_id: user.id, hackatime_project: PROJECT_NAME)
    return false unless link
    return false if Ship.window_taken.where(user_id: user.id).pluck(:hackatime_projects).flatten.include?(PROJECT_NAME)

    link.destroy!
    true
  end

  # Settled streak days are final for players; for the staff member's own simulated account they are worked out again from `from` on, so
  # a back-dated fill shows as a streak and the reset brings the real one back. Deletes this person's daily_results and welcome-back windows
  # from `from` on and settles again (both are derived from the ledger by Game::Settle). Each day keeps the pace it was first settled with
  # (personal_goal_minutes, NULL included), so a pace changed since never rewrites it and the reset gives back the same rows. Returns whether
  # anything was re-settled.
  def resettle!(user, from)
    last = DailyResult.where(user_id: user.id).maximum(:local_date)
    return false unless last && from <= last

    days = DailyResult.where(user_id: user.id, local_date: from..)
    paces = days.pluck(:local_date, :personal_goal_minutes).to_h
    days.delete_all
    WelcomeBackWindow.where(user_id: user.id, starts_on: from..).delete_all
    Game::Settle.call(user, paces: paces)
    true
  end

  # The 15-minute streak as it stands today WITHOUT simulated time, replayed from the ledger (for other people looking at a staff profile while
  # simulated time is on it). The settled rows can't be used: they were re-settled with the simulated time in.
  def real_streak_days(user, today:, config: Game::Config.current)
    first = Hours::Days.first_counted_date(user)
    return 0 if first > today

    seconds = Hours::Totals.seconds_by_date(user, first..today, simulated: false)
    results = Game::StreakCalculator.replay((first...today).map { |date| seconds.fetch(date, 0) }, config: config)
    (results.last&.state&.streak_15 || 0) + (seconds.fetch(today, 0) >= config.quick_seconds ? 1 : 0)
  end
end
