module Dms
  # The streak saver, ported from Save Point (62% of the players it reached built that day). A critical-lane candidate for the decider (Dms::Pacing): the deadline is
  # the end of the player's own local day, and there is something real to lose.
  #
  # Rules (section 2.3 of the proposal):
  #   - only for a streak of 3 or more days whose day has not counted yet;
  #   - the time is personal: the player's usual streak-mark time (the median of their last 7 counted days) plus 3 hours, kept between 18:00 and 21:00, else 19:30;
  #   - the 2-hour cooldown is respected: while today's mark could not count yet nothing is said, so "15 minutes saves it" is never untrue;
  #   - with a streak freeze ready only streaks of 7 days or more are reminded, and the copy says the freeze is there ("you have a streak freeze, which is used if you don't code today"); with no freeze nothing is added (Armand, 2026-12-16);
  #   - night coders are skipped (the day's mark came after 22:00 on 40 percent or more of their last counted days): quiet hours would hold it anyway;
  #   - one message a day, plus one "last call" at 21:15 for a streak of 7 days or more.
  # When a ship message is also due the decider merges the two (the ship first, the streak as its last line) and this message does not go.
  #
  # Its goal (the day counts) is marked by Dms::Conversions, from the subject's date.
  module StreakSaver
    KEY = "streak_saver".freeze

    module_function

    # A Dms::Pacing::Candidate (or nil). `state` is a Dms::Pacing::State.
    def candidate(state)
      user = state.user
      return nil unless user&.onboarded? && user.time_zone.present?

      config = state.config
      snapshot = state.streak
      days = snapshot.carried_quick
      return nil if days < config.streak_min_days || snapshot.quick_today_met
      return nil if snapshot.freeze_ready && days < config.streak_freeze_min_days
      return nil if snapshot.cooldown_ends_at && state.now < snapshot.cooldown_ends_at

      minute = state.local_now.hour * 60 + state.local_now.min
      return nil if minute < send_minute(state) || minute >= Notifications::Config.current.quiet_start
      return nil if night_coder?(state)

      date = state.today.iso8601
      return nil if merged_today?(user, date)

      subject = "#{KEY}:#{date}"
      first_sent = DmSend.where(user_id: user.id, subject_key: subject).exists?
      last_call = first_sent && days >= config.streak_freeze_min_days && minute >= config.streak_last_call_time
      return nil if first_sent && !last_call

      Pacing::Candidate.build(key: KEY, lane: "critical", need: :streak, subject_key: last_call ? "#{subject}:last" : subject, vars: vars(state, snapshot),
                              buttons_vars: { dashboard_url: Notifications::Links.dashboard }, bump: last_call, meta: { "streak_days" => days, "last_call" => last_call })
    end

    # The line that rides on a ship message when both are due: the ship first, the streak second.
    def tail_line(state)
      snapshot = state.streak
      "Your #{snapshot.carried_quick}-day streak also needs a #{state.game.quick_seconds / 60}-minute session today."
    end

    # Whether the streak saver would be due for this player if a ship message were not (the decider's merge test). Same rules, nothing offered.
    def due?(state) = !candidate(state).nil?

    # Minutes into the local day when the first message may go: the usual mark time plus 3 hours, 18:00 at the earliest and 21:00 at the latest.
    def send_minute(state)
      config = state.config
      marks = usual_marks(state)
      return config.streak_default_time if marks.empty?

      mid = marks.sort[marks.size / 2]
      (mid + config.streak_after_mark.to_i / 60).clamp(config.streak_from_hour * 60, config.streak_until_hour * 60)
    end

    # The local minute of day of the last mark on each of the last 7 counted days.
    def usual_marks(state)
      DailyResult.where(user_id: state.user.id, quick_met: true).where.not(last_mark_at: nil).order(local_date: :desc).limit(7).pluck(:last_mark_at).map do |at|
        local = at.in_time_zone(state.zone)
        local.hour * 60 + local.min
      end
    end

    def night_coder?(state)
      marks = usual_marks(state)
      marks.size >= 3 && marks.count { |minute| minute >= 22 * 60 }.fdiv(marks.size) >= state.config.streak_night_owl_share
    end

    # A ship message already carried this day's streak line.
    def merged_today?(user, date) = DmSend.where(user_id: user.id).where("vars ->> 'merged_streak_date' = ?", date).exists?

    def vars(state, snapshot)
      days = snapshot.carried_quick
      next_day = days + 1
      game = state.game
      {
        date: state.today.iso8601,
        streak_days: days,
        next_day: next_day,
        next_bonus: Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day)),
        next_bonus_text: Words.with_article(Dashboard::Presenter.percent_text(Game::BonusRamp.bps(next_day))),
        mark_minutes: game.quick_seconds / 60,
        mark_session: Words.with_article("#{game.quick_seconds / 60}-minute").capitalize,
        freeze_note: snapshot.freeze_ready ? " you have a streak freeze, which is used if you don't code today :)." : ""
      }
    end
  end
end
