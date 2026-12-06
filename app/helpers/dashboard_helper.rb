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

  # "Follow a guide" goes to Hack Club Jams, the app's one guide destination (Jams::URL; the app has no guide pages of its own).
  GUIDES_URL = Jams::URL
  # Hack Club's Slack sign-up page.
  SLACK_JOIN_URL = "https://slack.hackclub.com".freeze
end
