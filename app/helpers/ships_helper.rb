module ShipsHelper
  # A reviewer's to-do with its links made real (Ships::TodoText): each opens in a new tab. Everything else is escaped text, and a line break inside the
  # to-do ("\n") is a <br>. Put the result OUTSIDE a <label> that toggles a tick box, or the click toggles the box too.
  def todo_html(text, link_options = {})
    safe_join(Ships::TodoText.parts(text).map { |piece| piece.is_a?(Array) ? link_to(piece[0], piece[1], target: "_blank", rel: "noopener noreferrer", **link_options) : safe_join(piece.split("\n", -1), tag.br) })
  end

  # "usually about 2 days" (Ships::TypicalWait), or nil when there is too little data to say.
  def typical_wait = Ships::TypicalWait.text

  STATUS_LABELS = { "draft" => "Draft", "submitted" => "Waiting for review", "approved" => "Approved", "rejected" => "Rejected",
                    "changes_needed" => "Changes needed", "withdrawn" => "Withdrawn" }.freeze

  # The ship form's own error lines: the tutorial question's are shown next to the question.
  TUTORIAL_FIELDS = %i[tutorial_based made_it_own].freeze

  FIELD_LABELS = { description: "Description", repo_url: "Git link", demo_url: "Demo link", tutorial_url: "Tutorial link", tutorial_based: "", made_it_own: "", reviewer_notes: "",
                   base: "" }.freeze

  # "GitHub link should look like ..." sentences with the labels people see on the form.
  # `except`: attributes whose line is shown beside their field instead (the tutorial question), so one problem is not said twice.
  def ship_error_messages(ship, except: [])
    ship.errors.reject { |error| except.include?(error.attribute) }.map do |error|
      label = FIELD_LABELS.fetch(error.attribute, error.attribute.to_s.humanize)
      label.empty? ? error.message : "#{label} #{error.message}"
    end
  end

  # "1.5 hours", "1 hour", "0.25 hours".
  def ship_hours(seconds)
    number = number_with_precision(seconds / 3600.0, precision: 2, strip_insignificant_zeros: true)
    "#{number} #{number == '1' ? 'hour' : 'hours'}"
  end

  def ship_status_label(ship) = STATUS_LABELS.fetch(ship.status)

  # Badge colour classes per status; the label is always the words, never colour alone.
  STATUS_BADGES = { "draft" => "badge--muted", "submitted" => "badge--info", "approved" => "badge--success",
                    "rejected" => "badge--danger", "changes_needed" => "badge--warning", "withdrawn" => "badge--muted" }.freeze

  def ship_status_badge(ship)
    tag.span(ship_status_label(ship), class: "badge #{STATUS_BADGES.fetch(ship.status)} ship-status ship-status--#{ship.status}")
  end

  # The coins a ship of this window pays before any streak bonus, by the same code the payout uses (Coins::ShipPayout): the full rate to the gradient's start,
  # easing after it, the project's first ship later, and never marking down time coded before `coins.deflation_from`. Assumes the reviewer approves all of it.
  def ship_base_coins(window, user: current_user, config: Game::Config.current)
    dates = window.seconds_by_date.keys
    Coins::ShipPayout.call(approved_seconds: window.seconds, coded_seconds_by_date: window.seconds_by_date, first_ship: window.first_ship, config: config,
                           deflating_dates: config.deflating_dates(dates, Hours::Days.zone(user.time_zone))).base_coins
  end

  # The one plain line under the ship form's heading: "4 hours coded since Dec 6 · about 40 coins". Coins are ship_base_coins (no bonus, and what review
  # approves may be less), so it says "about". Nil when there is no time to ship yet.
  def ship_summary_line(window, readiness)
    return unless readiness == :ready && window.seconds.positive?

    coins = ship_base_coins(window)
    since = window.start_date&.strftime("%b %-d")
    [ "#{ship_hours(window.seconds)} coded#{" since #{since}" if since}", "about #{number_with_delimiter(coins)} #{coins == 1 ? 'coin' : 'coins'}" ].compact.join(" · ")
  end

  # The folded project details row on the ship form: "Pixel Pup · github.com/you/repo · you.itch.io/pup" (links without https://).
  def ship_details_summary(project)
    shorten = ->(url) { url.to_s.sub(%r{\Ahttps?://}i, "").delete_suffix("/").presence }
    [ project_saved_name(project), shorten.call(project.repo_url), shorten.call(project.demo_url) ].compact_blank.join(" · ")
  end

  # "Nov 3 to Nov 9" (or just "Nov 3" for one day).
  def ship_dates_text(first, last)
    return "" unless first && last

    first == last ? first.strftime("%b %-d") : "#{first.strftime('%b %-d')} to #{last.strftime('%b %-d')}"
  end

  # The owner's local date a ship was submitted on ("Nov 11" or "Nov 11, 2026"), so it lines up with the local dates in
  # the ship's window instead of the UTC date.
  def ship_submitted_on(ship, year: false)
    return unless ship.submitted_at

    date = Game::Days.local_date(ship.submitted_at, ship.user.time_zone)
    date.strftime(year ? "%b %-d, %Y" : "%b %-d")
  end

  # The ship prompts for the form (Ships::DeflationNotice), for the window's coded time and whether this is the project's first ship.
  def ship_deflation_notice(window, config = Game::Config.current)
    Ships::DeflationNotice.call(seconds: window.seconds, first_ship: window.first_ship, config: config)
  end

  # The ship form (views/ships/_sheet) is shown when the project can be shipped, or when a saved draft waits for more hours; otherwise the page says what is missing.
  def ship_form_shown?(readiness, ship) = readiness == :ready || (readiness == :no_hours && ship.persisted?)

  # The quiet line above the sheet: "Pixel Pup · ship 3 · 4 hours · Not sent yet". The coins ride in a span the phone shows (the sidebar has them on a desktop).
  def ship_project_line(project, window, coins)
    number = project.ships.where.not(status: %w[draft withdrawn]).count + 1
    safe_join([ [ project_saved_name(project), "ship #{number}", ship_hours(window.seconds), "Not sent yet" ].join(" \u00B7 "),
                tag.span(" \u00B7 about #{number_with_delimiter(coins)} #{coins == 1 ? 'coin' : 'coins'}", class: "ship-bar__coins") ])
  end

  # Where the checks look for commits: the player's own day the last ship's window closed (nil for a first ship). Only for the label ("since your last ship").
  def ship_has_earlier_ship?(project) = project.ships.window_taken.exists?

  # The Hack Club Auth verify link (the shop and merch pages use the same one).
  def ship_verify_link
    link_to "Verify with Hack Club", "https://auth.hackclub.com", target: "_blank", rel: "noopener noreferrer"
  end
end
