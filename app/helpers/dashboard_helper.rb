module DashboardHelper
  # A streak with less than this long left today is at stake: its pill turns urgent.
  STREAK_URGENT_SECONDS = 3 * 3600

  CLOCK_ICON = '<svg class="track__clock-icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2.5"/><path d="M12 7v5.5l3.5 2" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/></svg>'.html_safe.freeze
  CHECK_ICON = '<svg class="track__clock-icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>'.html_safe.freeze

  # A pill with words around a time that counts down by itself (countdown_controller.js): "Code in 2h 53m to keep your streak", "Week ends in 6d 2h". The server renders the first
  # reading and hands the JavaScript the end instant and the server's own "now" (ISO 8601); the JavaScript works out how far the device clock is from the server's once and counts against
  # the end instant, so a wrong device clock cannot change it and a page Turbo restores from its cache (the back button) shows the time left NOW, not the time left when the page was rendered. With `urgent_below` (seconds) the pill turns
  # urgent (`is-urgent`) while less than that is left. `small` is the card's size, `icon` puts the clock in front.
  def boost_clock(ends_at, now:, prefix: nil, suffix: nil, urgent_below: nil, small: false, icon: false)
    seconds = [ (ends_at - now).to_i, 0 ].max
    classes = class_names("track__clock", "track__clock--small": small, "is-urgent": urgent_below && seconds < urgent_below)
    parts = [ (CLOCK_ICON if icon), prefix, tag.span(countdown_text(seconds), data: { countdown_target: "time" }), suffix ].compact
    tag.span(safe_join(parts, " "), class: classes, data: { controller: "countdown", countdown_ends_at_value: ends_at.utc.iso8601(3), countdown_server_now_value: now.utc.iso8601(3), countdown_urgent_below_value: urgent_below.to_i })
  end

  # The same pill with no countdown: a calm line with a check ("Today counted") or plain words.
  def boost_note(text, small: false, check: false, icon: false)
    tag.span(safe_join([ (CHECK_ICON if check), text ].compact, " "), class: class_names("track__clock", "track__clock--small": small, "track__clock--done": check))
  end

  # "6d 2h" from a day up, "2h 53m" from an hour up, else "53m".
  def countdown_text(seconds)
    return "#{seconds / 86_400}d #{seconds % 86_400 / 3600}h" if seconds >= 86_400
    return "#{seconds / 3600}h #{seconds % 3600 / 60}m" if seconds >= 3600

    "#{seconds / 60}m"
  end

  # --- the redesigned stage (flag `dashboard_v2`, app/views/dashboard/v2) ---

  # "Wed 9": the short date on a day of the strip.
  def week_day_label(date) = date.strftime("%a %-d")

  # The classes of a day of the strip (`today` is the player's own date): its state, whether the goal was met, and how soon a narrowing strip drops it (the days three away first, then two away; yesterday, today and tomorrow stay).
  def week_day_classes(day, today)
    class_names("week-day", "week-day--#{day.state}", "week-day--met": day.counted && day.goal_met && day.state != :future, "week-day--blank": !day.counted,
                "week-day--near": (day.date - today).abs <= 1, "week-day--mid": (day.date - today).abs == 2, "week-day--far": (day.date - today).abs > 2)
  end

  # What a day of the strip says in words for assistive tech (the visible date and time are aria-hidden duplicates): never colour alone.
  def week_day_words(day)
    date = day.date.strftime("%A %-d %B")
    case day.state
    when :today
      "Today, #{date}: #{day.seconds.positive? ? "#{Dashboard::Duration.human(day.seconds)} worked so far" : "nothing worked yet"}, goal #{day.goal_met ? "met" : "not met yet"}."
    when :future
      day.needed_minutes ? "#{date}: about #{Dashboard::Duration.human(day.needed_minutes * 60)} needed." : "#{date}: nothing needed."
    else
      return "#{date}: before you joined." unless day.counted

      "#{date}: #{day.seconds >= 60 ? "#{Dashboard::Duration.human(day.seconds)} worked" : "nothing worked"}, goal #{day.goal_met ? "met" : "not met"}."
    end
  end

  # What a mark on the ship bar says in words (never colour alone): the streak's and the commits' states, and the ship mark.
  def ship_mark_words(mark)
    return mark.parts.map { |part| ship_mark_words(part) }.join(" ") if mark.parts

    case mark.key
    when :streak then mark.state == :done ? "Streak mark, #{mark.sub.split(' · ').first}: reached." : "Streak mark, #{mark.sub.split(' · ').first}: not yet."
    when :commit then "Commit mark, #{mark.sub}: #{{ done: "commit found", due: "due, no commit found yet", missed: "missed, no commit found", pending: "not yet" }.fetch(mark.state)}."
    when :goal then "Daily goal mark, #{mark.sub}: #{mark.state == :done ? "reached" : "not yet"}."
    else
      long = Dashboard::ShipBar.duration_text(Dashboard::NextStep::LONG_WINDOW)
      where = if mark.at_seconds.zero? then "now (#{long} since your last ship)"
      elsif mark.at_seconds >= Dashboard::NextStep::LONG_WINDOW then long
      else "#{mark.sub} today (#{long} since your last ship)"
      end
      "Ship mark, #{where}: #{mark.state == :due ? "reached, time to ship" : "not yet"}."
    end
  end

  # --- the calendar panel (dashboard/v2/_calendar) ---

  # "1 hour a day", "30 minutes a day": a pace in words.
  def calendar_pace_words(minutes) = "#{Dashboard::Duration.human(minutes * 60)} a day"

  # "28 Dec".
  def calendar_date_text(date) = date.strftime("%-d %b")

  # The classes of a cell of the grid: its state, and whether the day's goal was met (green hours, never a badge or a bar).
  def calendar_cell_classes(day)
    class_names("cal-cell", "cal-cell--#{day.state.to_s.dasherize}", "cal-cell--blank": !day.counted, "cal-cell--met": day.counted && day.goal_met && day.state.in?(%i[past today]))
  end

  # What a cell says in words (the visible date and time sit next to it): never colour alone.
  def calendar_cell_words(day)
    case day.state
    when :past
      return "before you joined" unless day.counted

      [ day.seconds >= 60 ? "#{Dashboard::Duration.human(day.seconds)} worked" : "nothing worked", (day.goal_met ? "goal met" : "under goal"), ("streak day" if day.quick_met) ].compact.join(", ")
    when :today
      [ "today", (day.seconds >= 60 ? "#{Dashboard::Duration.human(day.seconds)} worked so far" : "nothing worked yet"), (day.goal_met ? "goal met" : "goal not met yet"),
        ("streak day" if day.quick_met) ].compact.join(", ")
    when :future then day.needed_minutes ? "about #{Dashboard::Duration.human(day.needed_minutes * 60)} needed" : "nothing needed"
    when :prize_day then "your prize lands around this day"
    when :after then "done, nothing more needed"
    else "after the program"
    end
  end

  # The badge in the panel's title: how the pace they chose stands against the prize (nil with no prize to judge).
  def calendar_badge(plan)
    return unless plan

    case plan.needed.state
    when :reached then [ "Enough for it", :ok ]
    when :on_chosen then [ "On track", :ok ]
    else [ "Behind", :behind ]
    end
  end

  # The lead of the panel in plain words: [what is to go and by when, a second sentence about the pace they chose or nil].
  def calendar_lead(plan, prize)
    return [ "Pick a prize in the Armoury and this shows how long it needs.", nil ] unless plan && prize

    needed = plan.needed
    return [ "You have enough coins for the #{prize.name}.", nil ] if plan.reached?

    hours = plan.hours_to_go
    ends = needed.ends_on&.then { |date| calendar_date_text(date) }
    about = "About #{hours} #{'hour'.pluralize(hours)} to go for the #{prize.name}."
    case needed.state
    when :on_chosen
      [ about, nil ] # the badge says they are on track, and the goal slider has the day
    when :raised
      [ about, "#{calendar_pace_words(needed.chosen_minutes)} won't make it#{" by #{ends}" if ends}. #{calendar_pace_words(needed.minutes)} is the least that does." ]
    else
      [ about, "Even #{calendar_pace_words(needed.minutes)} lands after the program ends#{" on #{ends}" if ends}." ]
    end
  end

  # The day the prize lands at a pace, short ("Wed 30 Dec") for the goal slider, judged on the coins still missing (PrizePlan).
  def goal_slider_date(plan, minutes)
    plan.eta(minutes).strftime("%a %-d %b") if plan.reaches?(minutes)
  end

  # "Follow a guide" goes to Hack Club Jams, the app's one guide destination (Jams::URL; the app has no guide pages of its own).
  GUIDES_URL = Jams::URL
  # Hack Club's Slack sign-up page.
  SLACK_JOIN_URL = "https://slack.hackclub.com".freeze

  # Where the Slack invite is still open (the player has not linked Slack): the gear menu offers "Join Hack Club's Slack" while this holds.
  def slack_invite_open?(user) = user.slack_id.blank?
end
