module Dashboard
  # Everything the earning line and its "Your boosts" pop-up say, as ready-made values and sentences (the views have no rules of their own).
  # Built from the page's Dashboard::Presenter so the line, the streak card and the payout read the same streak numbers:
  #
  #   rate    Game::EarningRate: base + streak + crew (+ quest), additive, with the part still locked today kept apart
  #   streak  the 15-minute streak card: days, today's bonus, the next step up, whether today has counted, the freeze, a broken streak
  #   crew    (flag `team`) Teams::Today: members and who has coded today, whether today's bonus is unlocked, the invite link
  #   merch   (flag `merch_track`) MerchTrack::Panel: this week's item, progress, claim or what blocks it, and next week's teaser
  #
  # Merch is never part of the coins an hour: it is its own line. Every number comes from Game::Config, Teams::Config and the merch config.
  class Boosts
    Piece = Data.define(:text, :active, :key)

    Streak = Data.define(:state, :days, :headline, :today_text, :next_text, :counted_text, :counted, :freeze_text, :freeze_ready, :freeze_help,
                         :broken_text)

    Teaser = Data.define(:item, :starts_on)

    # The streak pop-up's track: days so far on a bar that runs to the ramp's last day, with a few marked days and the bonus each pays, and the end
    # of the player's local day (when a day not yet counted runs out).
    StreakTrack = Data.define(:days, :max_day, :fill_percent, :milestones, :ends_at)
    Milestone = Data.define(:day, :percent_text, :reached, :position)

    # The free-merch pop-up's track: goal days met this week on a bar of one step per day needed, and the end of the merch week in the player's zone.
    MerchWeek = Data.define(:met, :required, :fill_percent, :steps, :ends_at)
    Step = Data.define(:number, :reached, :position, :last)

    # The days of the ramp worth marking on the bar (the last day is always marked): the early step, the midpoint, the run-in to the top.
    MILESTONE_DAYS = [ 3, 7, 10 ].freeze

    attr_reader :presenter

    def initialize(presenter)
      @presenter = presenter
    end

    # --- the earning line ---

    def rate
      @rate ||= Game::EarningRate.for(user, streak_bps: streak_bps_today, streak_active: snapshot.quick_today_met, crew: crew)
    end

    def coins_text = "#{rate.coins_per_hour} #{rate.coins_per_hour == 1 ? 'coin' : 'coins'}/hr"

    # "10 base", "+20% streak", "+5% crew", "+30% quests", the locked ones marked so the view can mute them.
    def pieces
      @pieces ||= [ Piece.new(text: "#{rate.base} base", active: true, key: :base) ] + rate.parts.filter_map do |part|
        next if part.bps.zero? && !part.active

        Piece.new(text: "+#{Presenter.percent_text(part.bps)} #{PART_NAMES.fetch(part.key)}", active: part.active, key: part.key)
      end
    end

    PART_NAMES = { streak: "streak", crew: "crew", quest: "quests" }.freeze

    # One short line on what would raise the rate right now, or nil when everything is unlocked.
    def raise_hint
      locked = rate.parts.find { |part| !part.active && part.bps.positive? }
      return unless locked

      percent = Presenter.percent_text(locked.bps)
      case locked.key
      when :streak then "Code #{Presenter.minutes_text(minutes_to_quick)} more to add +#{percent}."
      when :crew then "+#{percent} more once a crewmate codes today."
      end
    end

    # Free merch is not coins: a separate line, only with the flag on and an item this week.
    def merch_line
      return unless merch

      merch.status.state.in?(%i[claimable]) ? "Free merch earned. Claim it" : "+ free merch this week"
    end

    # --- the streak card ---

    def streak
      @streak ||= build_streak
    end

    # --- the crew ---

    # Teams::Today, or nil with the `team` flag off.
    def crew
      return @crew if defined?(@crew)

      @crew = Teams::Today.for(user, now: presenter.now)
    end

    def crew_bonus_text = Presenter.percent_text(Teams::Config.current.bonus_bps)

    # The headings of the pop-up's groups, each with its own bonus: "Streak +15.7%", "Crew +5%", "Free merch".
    def streak_heading
      part = rate.parts.find { |candidate| candidate.key == :streak }
      part && part.bps.positive? ? "Streak +#{Presenter.percent_text(part.bps)}" : "Streak"
    end

    def crew_heading = "Crew +#{crew_bonus_text}"

    def streak_track
      max = config.ramp_bps.size
      days = streak.days
      days_marked = MILESTONE_DAYS.select { |day| day < max } + [ max ]
      marks = days_marked.map do |day|
        Milestone.new(day: day, percent_text: Presenter.percent_text(config.ramp_bps.fetch(day - 1)), reached: days >= day, position: (day * 100.0 / max).round(2))
      end
      StreakTrack.new(days: days, max_day: max, fill_percent: ([ days, max ].min * 100.0 / max).round(2), milestones: marks, ends_at: local_midnight(presenter.today_date + 1))
    end

    # --- the merch track ---

    def merch
      return @merch if defined?(@merch)

      @merch = (MerchTrack::Panel.for(user, today: presenter.today_date, now: presenter.now) if Features.enabled?(:merch_track))
    end

    def merch_week
      progress = merch.status.progress
      required = progress.required
      met = progress.met
      steps = (1..required).map { |number| Step.new(number: number, reached: met >= number, position: (number * 100.0 / required).round(2), last: number == required) }
      MerchWeek.new(met: met, required: required, fill_percent: ([ met, required ].min * 100.0 / required).round(2), steps: steps,
                    ends_at: local_midnight(merch.status.week.ends_on + 1))
    end

    # Next week's item, nil when there is none (past the end of the list).
    def merch_teaser
      return unless merch

      next_week = Game::Weeks.week_starting(merch.status.week.starts_on + 7)
      item = MerchTrack::Track.item_for(next_week)
      Teaser.new(item: item, starts_on: next_week.starts_on) if item
    end

    def merch_days_left
      count = merch.status.progress.open_days
      "#{count} #{count == 1 ? 'day' : 'days'} left this week"
    end

    # Whether the pop-up has anything to show beyond the streak (the button is always there: the streak is not behind a flag).
    def attention? = merch&.status&.can_claim? || false

    private

    # The start of a local date in the player's zone: when the day before it ends.
    def local_midnight(date) = Hours::Days.zone(user.time_zone).local(date.year, date.month, date.day)

    def user = presenter.user

    def snapshot = presenter.streak_snapshot

    def config = Game::Config.current

    def quick_minutes = config.quick_seconds / 60

    def minutes_to_quick = [ ((config.quick_seconds - snapshot.today_seconds) / 60.0).ceil, 1 ].max

    # What a day coded today earns on the streak: the ramp for the day it would be (today's streak day), with the welcome-back floor.
    def streak_bps_today = presenter.projected_streak_bps(snapshot.carried_quick + 1, presenter.today_date)

    def build_streak
      snap = snapshot
      days = snap.quick_days
      state = if days.positive? then (snap.last_day_frozen && !snap.quick_today_met ? :frozen : :active)
      elsif snap.best_quick.positive? then :broken
      else :empty
      end
      Streak.new(state: state, days: days, headline: streak_headline(state, days), today_text: today_text(snap),
                 next_text: next_text(snap, days), counted_text: counted_text(snap), counted: snap.quick_today_met,
                 freeze_text: freeze_text(snap), freeze_ready: snap.freeze_ready, freeze_help: freeze_help,
                 broken_text: (broken_text if state == :broken))
    end

    def streak_headline(state, days)
      case state
      when :empty then "No streak yet"
      when :broken then "Streak broken"
      else "#{Presenter.days_text(days)} in a row"
      end
    end

    # Today's bonus, in words: what a qualifying day today pays (bonus_message of the presenter says "once the day closes"; this is the number).
    def today_text(snap)
      "Today's bonus: +#{Presenter.percent_text(streak_bps_today)}" if snap.quick_today_met
    end

    # The step up: tomorrow's bonus, and where the ramp tops out ("+13.1% tomorrow, 20% max at day 14").
    def next_text(snap, days)
      top_day = config.ramp_bps.size
      top = Presenter.percent_text(config.ramp_bps.last)
      if snap.quick_today_met
        return "At the #{top} max. Keep it going." if days >= top_day

        "+#{Presenter.percent_text(presenter.projected_streak_bps(snap.carried_quick + 2, presenter.today_date + 1))} tomorrow, #{top} max at day #{top_day}"
      else
        "#{top} max at day #{top_day}"
      end
    end

    def counted_text(snap)
      return "Today has counted." if snap.quick_today_met

      keep = snap.carried_quick.positive? ? "keep your streak" : "start a streak"
      "Code #{Presenter.minutes_text(minutes_to_quick)} more to #{keep} and earn +#{Presenter.percent_text(streak_bps_today)} today."
    end

    # "1 freeze ready", or when it is spent, the coding days in a row that bring it back (it counts qualifying days, not calendar days).
    def freeze_text(snap)
      return "1 freeze ready" if snap.freeze_ready

      left = [ config.freeze_regen_days - snap.days_since_freeze.to_i, 1 ].max
      "Freeze back after #{Presenter.days_text(left)} of coding in a row"
    end

    def freeze_help = "A freeze saves your streak the first day you miss, so one bad day does not reset it."

    # What was lost and how fast it comes back.
    def broken_text
      lost = DailyResult.where(user_id: user.id).where("streak_15 > 0").chronological.last&.streak_15 || snapshot.best_quick
      first = Presenter.percent_text(config.ramp_bps.first)
      top = Presenter.percent_text(config.ramp_bps.last)
      "You lost a #{lost}-day streak. A new one starts at +#{first} on day 1 and is back to the #{top} max by day #{config.ramp_bps.size}."
    end
  end
end
