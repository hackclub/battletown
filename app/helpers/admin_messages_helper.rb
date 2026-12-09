# Small helpers for the engine DM pages (app/views/admin/messages).
module AdminMessagesHelper
  SEND_BADGES = { "sent" => "badge--success", "queued" => "badge--warning", "held_out" => "badge--info", "skipped" => "badge--muted", "failed" => "badge--danger" }.freeze
  EM_DASH = "—".freeze

  # "31%" for a fraction; a dash when there is nobody to measure.
  def dm_percent(rate) = rate.nil? ? EM_DASH : "#{number_with_precision(rate * 100, precision: 1, strip_insignificant_zeros: true)}%"

  # "31% (24 of 77)".
  def dm_rate(part, whole)
    return EM_DASH if whole.to_i.zero?

    tag.span(class: "dm-rate") { safe_join([ dm_percent(part.to_f / whole), tag.small("#{number_with_delimiter(part)} of #{number_with_delimiter(whole)}") ]) }
  end

  # "22% to 41%" for a Wilson interval ([low, high] fractions), a dash when there is none.
  def dm_interval(interval)
    return EM_DASH unless interval

    "#{dm_percent(interval.first)} to #{dm_percent(interval.last)}"
  end

  def dm_time(time) = time ? time.utc.strftime("%-d %b %H:%M") : EM_DASH

  def dm_cooldown(message) = message.cooldown_hours.zero? ? "None" : "#{message.cooldown_hours} h"

  # The status of a send in words, with the reason it did not go out when it did not ("Skipped: not delivered").
  def dm_send_status(send)
    label = send.status.humanize
    label = "#{label}: #{send.skip_reason.humanize.downcase}" if send.skip_reason.present?
    safe_join([ admin_badge(label, SEND_BADGES.fetch(send.status, "badge--muted")), (admin_badge("Test", "badge--primary") if send.test) ].compact, " ")
  end

  # What a person did with a send, in words.
  def dm_send_response(send)
    parts = []
    parts << "Clicked #{send.clicks > 1 ? "#{send.clicks} times" : 'once'}" if send.clicked_at
    parts << "Pressed #{send.action.humanize.downcase}" if send.acted_at
    parts << "Opted out" if send.opted_out_at
    parts.empty? ? EM_DASH : parts.join(", ")
  end

  # The trigger as words, keeping a trigger the code does not list.
  def dm_trigger(message) = Dms::Triggers.label(message.trigger)

  # The short name for a table cell (the long description is its tooltip and shows on the edit page).
  def dm_trigger_short(message) = Dms::Triggers.short(message.trigger)

  def dm_audience_options = Dms::Audiences.names.map { |name| [ name.humanize, name ] }

  # Slack-style HTML of a message text (see Dms::SlackMarkup).
  def slack_html(text) = Dms::SlackMarkup.to_html(text)
end
