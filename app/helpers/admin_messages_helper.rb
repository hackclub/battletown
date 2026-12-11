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

  # --- pasted Block Kit in the preview (admin/messages/_block_kit). Everything goes through tag helpers or slack_html, so it is escaped. ---

  RICH_STYLES = { "code" => :code, "bold" => :strong, "italic" => :em, "strike" => :s }.freeze
  BROADCASTS = %w[here channel everyone].freeze

  # Slack's Block Kit Builder with these blocks loaded, to see Slack's exact look.
  def block_kit_builder_url(blocks) = "#{Dms::BlockKit::BUILDER_URL}/##{ERB::Util.url_encode(JSON.generate({ blocks: blocks }))}"

  # An address that may become a link or a picture here: http(s) only, anything else is dropped (nil).
  def block_kit_url(url) = url.is_a?(String) && url.match?(%r{\Ahttps?://[^\s"'<>]+\z}i) ? url : nil

  # A text object: mrkdwn drawn like message text, plain_text as it is (line breaks kept).
  def block_kit_text(object)
    return "" unless object.is_a?(Hash)
    return slack_html(object["text"].to_s) if object["type"] == "mrkdwn"

    safe_join(object["text"].to_s.split("\n", -1), tag.br)
  end

  # A button, a picture or a text inside a section, context or actions block. Anything else is named, muted.
  def block_kit_element(element, small: false)
    return "" unless element.is_a?(Hash)

    case element["type"]
    when "button"
      style = element["style"].presence_in(DmVariant::STYLES)
      tag.span(block_kit_text(element["text"]).presence || "(no text)", class: [ "slack-msg__button", ("slack-msg__button--#{style}" if style) ],
                                                                         title: block_kit_url(element["url"]) || element["action_id"].to_s)
    when "image"
      src = block_kit_url(element["image_url"])
      src ? tag.img(src: src, alt: element["alt_text"].to_s, class: (small ? "slack-block__icon" : "slack-block__thumb"), loading: "lazy", referrerpolicy: "no-referrer") : ""
    when "mrkdwn", "plain_text" then tag.span(block_kit_text(element), class: "slack-block__words")
    else tag.span("(a #{element['type'].presence || 'untyped'} element)", class: "slack-block__other")
    end
  end

  # The parts of a rich_text block: paragraphs, lists (bullet or numbered, indented), quotes and code blocks.
  def block_kit_rich_text(parts)
    safe_join(Array(parts).filter_map do |part|
      next unless part.is_a?(Hash)

      case part["type"]
      when "rich_text_section" then tag.p(block_kit_rich_inline(part["elements"]), class: "slack-msg__text")
      when "rich_text_quote" then tag.blockquote(block_kit_rich_inline(part["elements"]), class: "slack-rich__quote")
      when "rich_text_preformatted" then tag.pre(block_kit_rich_inline(part["elements"]), class: "slack-rich__pre")
      when "rich_text_list"
        items = Array(part["elements"]).map { |item| tag.li(block_kit_rich_inline(item.is_a?(Hash) ? item["elements"] : nil)) }
        content_tag(part["style"] == "ordered" ? :ol : :ul, safe_join(items), class: "slack-rich__list", data: { indent: part["indent"].to_i.clamp(0, 4) })
      end
    end)
  end

  # The pieces of one rich text line: styled text, links, :emoji:, and @someone / #channel chips (Slack shows the names; the ids are what we have).
  def block_kit_rich_inline(elements)
    safe_join(Array(elements).filter_map do |element|
      next unless element.is_a?(Hash)

      case element["type"]
      when "text" then block_kit_styled(safe_join(element["text"].to_s.split("\n", -1), tag.br), element["style"])
      when "link"
        words = element["text"].presence || element["url"].to_s
        href = block_kit_url(element["url"])
        block_kit_styled(href ? link_to(words, href, rel: "noreferrer noopener") : words, element["style"])
      when "emoji" then ":#{element['name']}:"
      when "user" then tag.span("@#{element['user_id']}", class: "slack-rich__chip")
      when "usergroup" then tag.span("@#{element['usergroup_id']}", class: "slack-rich__chip")
      when "channel" then tag.span("##{element['channel_id']}", class: "slack-rich__chip")
      when "broadcast" then tag.span("@#{element['range'].presence_in(BROADCASTS) || 'here'}", class: "slack-rich__chip")
      end
    end)
  end

  def block_kit_styled(html, style)
    return html unless style.is_a?(Hash)

    RICH_STYLES.reduce(html) { |inner, (name, wrapper)| style[name] == true ? content_tag(wrapper, inner) : inner }
  end
end
