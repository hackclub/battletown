module ShipsHelper
  STATUS_LABELS = { "draft" => "Draft", "submitted" => "Waiting for review", "approved" => "Approved", "rejected" => "Needs changes",
                    "withdrawn" => "Withdrawn" }.freeze

  # The ship form's own error lines: the tutorial question's are shown next to the question.
  TUTORIAL_FIELDS = %i[tutorial_based made_it_own].freeze

  FIELD_LABELS = { description: "Description", repo_url: "GitHub link", demo_url: "Demo link", tutorial_url: "Tutorial link", tutorial_based: "", made_it_own: "",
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
                    "rejected" => "badge--danger", "withdrawn" => "badge--muted" }.freeze

  def ship_status_badge(ship)
    tag.span(ship_status_label(ship), class: "badge #{STATUS_BADGES.fetch(ship.status)} ship-status ship-status--#{ship.status}")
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

  # The hours a number of seconds stands for, whole when it is ("5"), for the copy on the form.
  def ship_config_hours(seconds)
    value = Rational(seconds, 3600)
    value.denominator == 1 ? value.to_i : value.round(2).to_f
  end

  # The coins an hour at the floor ("8"), whole when it is.
  def ship_floor_rate(config = Game::Config.current)
    value = config.deflated_coins_per_hour
    value.denominator == 1 ? value.to_i : value.round(1).to_f
  end

  # The Hack Club Auth verify link (the shop and merch pages use the same one).
  def ship_verify_link
    link_to "Verify with Hack Club", "https://auth.hackclub.com", target: "_blank", rel: "noopener noreferrer"
  end
end
