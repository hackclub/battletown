# Markup helpers for the weekly merch track (app/views/merch, app/views/dashboard/_merch). Every state is said in words;
# the dot glyphs and colours are decoration on top of that.
module MerchHelper
  # The glyph inside a day's dot: a different shape per state, so the dots read without colour.
  DAY_MARKS = { met: "✓", missed: "–", pending: "…", future: "", not_counted: "·" }.freeze

  # The screen-reader (and tooltip-free) text for one day.
  DAY_TEXT = {
    met: "goal met",
    missed: "goal not met",
    pending: "still counting, it settles once the day has closed",
    future: "still to come",
    not_counted: "before you signed up, so it does not count"
  }.freeze

  STATE_BADGES = {
    claimed: [ "Claimed", "badge--warning" ],
    fulfilled: [ "Fulfilled", "badge--success" ],
    cancelled: [ "Cancelled", "badge--muted" ],
    claimable: [ "Ready to claim", "badge--success" ],
    needs_verification: [ "Locked for now", "badge--warning" ],
    needs_ship: [ "Locked for now", "badge--warning" ],
    in_progress: [ "In progress", "badge--info" ],
    fresh_start: [ "Fresh start next week", "badge--muted" ]
  }.freeze

  def merch_day_mark(day) = DAY_MARKS.fetch(day.state)

  LEGEND = { met: "✓ goal met", pending: "… still counting", missed: "– no goal that day", not_counted: "· before you signed up" }.freeze

  # The legend lists only the marks on screen, so a row of dashes never comes with a key for ticks nobody has.
  def merch_legend(progress)
    states = progress.days.map(&:state).uniq
    LEGEND.filter_map { |state, text| text if states.include?(state) }.join(" · ")
  end

  # "Friday 13 November: goal met" (plus "today" on today's dot).
  def merch_day_text(day)
    "#{day.date.strftime('%A %-d %B')}#{' (today)' if day.today}: #{DAY_TEXT.fetch(day.state)}"
  end

  def merch_state_badge(status)
    text, variant = STATE_BADGES.fetch(status.state)
    tag.span(text, class: class_names("badge", variant))
  end

  # "13 Nov to 19 Nov", for a Game::Weeks::Week.
  def merch_week_range(week) = "#{week.starts_on.strftime('%-d %b')} to #{week.ends_on.strftime('%-d %b')}"

  # The item's picture (app/assets/images/merch/<image>, or a path under app/assets/images) when the caller wants one (`picture: true`, the dashboard's
  # pop-up). An item with no picture file yet gets nothing there, so the row is title and description only, never a wrong stand-in or an empty circle.
  # Without `picture` (the /merch page) it is the emoji in the round badge.
  def merch_item_art(item, picture: true)
    return tag.span(item.emoji, class: "merch-item__emoji", aria: { hidden: true }) unless picture

    file = item.image
    path = file.include?("/") ? file : "merch/#{file}" if file
    return unless path && Rails.root.join("app/assets/images", path).file?

    image_tag(path, alt: "", class: "merch-item__picture", width: 96, height: 96, loading: "lazy")
  end
end
