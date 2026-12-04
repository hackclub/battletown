module DashboardHelper
  # The time left until `ends_at`, as text that counts down by itself (countdown_controller.js). "07:02:06" (`:clock`, a day or less to go) or
  # "4d 7h" (`:days`, more than a day); the server renders the first reading, so it is right without JavaScript and the controller only keeps it ticking.
  def boost_countdown(ends_at, now:)
    seconds = [ (ends_at - now).to_i, 0 ].max
    format = seconds >= 86_400 ? :days : :clock
    tag.span(countdown_text(seconds, format), class: "track__time", data: { controller: "countdown", countdown_end_value: (ends_at.to_f * 1000).to_i })
  end

  def countdown_text(seconds, format)
    if format == :days
      "#{seconds / 86_400}d #{seconds % 86_400 / 3600}h"
    else
      format("%02d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    end
  end
  # "Follow a guide" goes to Hack Club Jams, the app's one guide destination (Jams::URL; the app has no guide pages of its own).
  GUIDES_URL = Jams::URL
  # Hack Club's Slack sign-up page.
  SLACK_JOIN_URL = "https://slack.hackclub.com".freeze
end
