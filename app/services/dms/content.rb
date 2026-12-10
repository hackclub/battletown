require "json"

module Dms
  # What the dispatcher sends for one "dm" outbox row: the text (also Slack's notification and fallback text) and the Block Kit blocks.
  #
  # Blocks: a section with the text, then (while DM_GIFS=1 and the variant has a pool) one image block (Dms::Gifs), then one actions block holding the variant's buttons (none when the variant has none). Nothing is added: a person
  # stops these messages with the intro DM's Unsubscribe button, or the "Battletown DMs" switch in Settings.
  # - A link button points at our own tracked address, /m/:token?b=<position of the button in the variant>, which counts the click and redirects.
  # - An action button carries action_id "dm:<message key>:<action>" and a JSON value {"t": <dm_send token>, "v": <value_template filled in>}. Slack
  #   needs the app to have interactivity switched on to deliver the press; the handler is a later change.
  Content = Struct.new(:text, :blocks, keyword_init: true) do
    # nil when there is nothing true to send (the send is no longer queued, the message was switched off or deleted, the person muted DMs, the copy cannot be
    # filled in from the stored values): the dispatcher then cancels the row, as it does for every other message that went stale.
    def self.build(row, user)
      send = DmSend.includes(:dm_message, :dm_variant).find_by(id: row.subject_id, user_id: user.id)
      return nil unless send && send.status == "queued" && !send.holdout && send.dm_variant
      return nil unless send.dm_message.enabled? || send.test
      return nil if user.dm_muted_at

      for_send(send)
    end

    # Text plus a row of buttons, the same section + actions blocks an engine DM has, for the fixed notifications (Notifications::Message). `buttons` are
    # Block Kit button elements (see .link_button / .action_button); with none, only the section is sent.
    def self.with_buttons(text, buttons)
      blocks = [ { type: "section", text: { type: "mrkdwn", text: text } } ]
      blocks << { type: "actions", elements: buttons } if buttons.any?
      new(text: text, blocks: blocks)
    end

    # A button that opens `url` (no action_id needed beyond Slack's uniqueness rule within one block).
    def self.link_button(label, url, action_id:, style: nil)
      { type: "button", text: { type: "plain_text", text: label.to_s.first(DmVariant::LABEL_MAX) }, action_id: action_id, url: url }.tap { |button| button[:style] = style if style }
    end

    # A button that sends a press to SlackInteractions with `value` (any JSON-able thing, up to 2000 characters once encoded).
    def self.action_button(label, action_id:, value:, style: nil)
      { type: "button", text: { type: "plain_text", text: label.to_s.first(DmVariant::LABEL_MAX) }, action_id: action_id, value: JSON.generate(value) }.tap { |button| button[:style] = style if style }
    end

    def self.for_send(send)
      variant = send.dm_variant
      vars = send.vars
      text = Template.render(variant.body, vars)
      return nil unless text && variant.renderable?(vars)

      key = send.dm_message.key
      text = Pacing::Extras.wrap(text, vars)
      buttons = variant.buttons.each_with_index.filter_map { |button, index| element(button, index, send, key, vars) unless left_out?(button, vars) }
      buttons.concat(Pacing::Extras.elements(send, key, variant.buttons.size))
      blocks = [ { type: "section", text: { type: "mrkdwn", text: text } } ]
      image = Gifs.block_for(send)
      blocks << image if image
      blocks << { type: "actions", elements: buttons } if buttons.any?
      new(text: text, blocks: blocks)
    end

    # An optional button whose label or value cannot be filled in is not shown (the position of the others, counted for tracked links, does not move).
    def self.left_out?(button, vars)
      return false unless button["optional"] == true

      field = button["kind"] == "link" ? "url_template" : "value_template"
      Template.render(button["label"], vars, escape: :none).nil? || (button[field].present? && Template.render(button[field], vars, escape: :none).nil?)
    end
    private_class_method :left_out?

    def self.element(button, index, send, key, vars)
      label = Template.render(button["label"], vars, escape: :none)
      base = { type: "button", text: { type: "plain_text", text: label.to_s.first(DmVariant::LABEL_MAX) } }
      base[:style] = button["style"] if button["style"]
      if button["kind"] == "link"
        base.merge(action_id: "dm:#{key}:link#{index}", url: Notifications::Links.dm_click(send.token, index))
      else
        value = button["value_template"] ? Template.render(button["value_template"], vars, escape: :none) : nil
        base.merge(action_id: "dm:#{key}:#{button['action_id']}", value: JSON.generate({ t: send.token, v: value }))
      end
    end
    private_class_method :element

    # The address a link button redirects to, with the person's values filled in, or nil when `position` is not a link button of this send's variant or the
    # address is not a plain http(s) one.
    def self.link_target(send, position)
      own = send.dm_variant&.buttons&.size.to_i
      return Pacing::Extras.link_target(send, position - own) if position.is_a?(Integer) && position >= own

      button = send.dm_variant&.buttons&.at(position) if position.is_a?(Integer) && position >= 0
      return nil unless button.is_a?(Hash) && button["kind"] == "link"

      url = Template.render(button["url_template"], send.vars, escape: :url)
      uri = url && URI.parse(url)
      uri.is_a?(URI::HTTP) && uri.host.present? ? url : nil
    rescue URI::InvalidURIError
      nil
    end
  end
end
