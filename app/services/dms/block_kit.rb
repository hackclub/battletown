require "json"

module Dms
  # Block Kit pasted into a variant (DmVariant#blocks), as Slack's Block Kit Builder copies it. When a variant has it, it is the message: Dms::Content sends
  # these blocks (with pacing's lead and tail around them, then the variant's GIF and buttons) instead of the one text section, and the variant's `body` is
  # only the notification text Slack shows in the push and the sidebar.
  #
  # - {variables} work in any string, escaped by where they sit (Dms::Template): an address ("url", or any key ending in "_url": "image_url", a video's
  #   "title_url") percent-encodes the value like a link button, the text of a "mrkdwn" object escapes it like message text, and everything else (plain_text, rich text) takes it as it is (Slack shows those
  #   literally). One variable with no value makes the whole thing unrenderable, as with the text.
  # - Buttons work like the engine's own (.wire): one with a url goes through our tracked address (/m/:token?k=<n>, Dms::Content.block_link_target), and one
  #   without sends {"t": <dm_send token>, "v": <its value>} under action_id "dm:<message key>:<its action_id>", so Dms::ButtonHandler hears the press.
  # - Anything nothing in a DM can answer (menus, pickers, text boxes, input blocks, and a button with no url whose action_id Dms::ButtonHandler does not
  #   know for this message) is refused when the variant is saved (.problems). Pressed, such a button would only swap the whole card for a note that it is
  #   not active.
  module BlockKit
    MAX_BLOCKS = 40 # Slack allows 50 in a message; room is kept for what the engine adds (lead, tail, GIF, buttons)
    MAX_SIZE = 30_000 # characters of JSON
    VALUE_MAX = 1_900 # a button's value: Slack allows 2000, and the engine wraps it with the send's token
    UNANSWERED = %w[static_select multi_static_select external_select multi_external_select users_select multi_users_select conversations_select
                    multi_conversations_select channels_select multi_channels_select overflow datepicker datetimepicker timepicker checkboxes radio_buttons
                    plain_text_input email_text_input number_input url_text_input rich_text_input file_input].freeze
    SHAPE = 'Block Kit must be a list of blocks or {"blocks": [...]}'.freeze
    BUILDER_URL = "https://app.slack.com/block-kit-builder".freeze

    module_function

    # [blocks, nil] for what Block Kit Builder copies ({"blocks": [...]}, any other top-level key ignored) or a bare list; [nil, "why"] when it cannot be read;
    # [nil, nil] for nothing (blank, or an empty list).
    def parse(text)
      return [ nil, nil ] if text.to_s.strip.empty?

      data = JSON.parse(text.to_s)
      blocks = data.is_a?(Hash) ? data["blocks"] : data
      return [ nil, SHAPE ] unless blocks.is_a?(Array)

      [ blocks.presence, nil ]
    rescue JSON::ParserError => error
      [ nil, "That is not valid JSON: #{error.message.first(200)}" ]
    end

    # Every {name} used in any string anywhere in the blocks.
    def variables(blocks) = strings(blocks).flat_map { |text| Template.variables(text) }.uniq

    # A deep copy with the {variables} filled in, or nil when any of them has no value.
    def render(blocks, vars)
      values = (vars || {}).to_h.transform_keys(&:to_s)
      return nil if variables(blocks).any? { |name| values[name].nil? }

      fill(blocks, values, nil, nil)
    end

    # The first words a person would read (a header, a section's text or fields, rich text, a context line), one squished line each, for the notification
    # text when the author leaves it empty. "" when there are none.
    def fallback_text(blocks)
      text = Array(blocks).lazy.filter_map { |block| readable(block).presence if block.is_a?(Hash) }.first.to_s
      text.lines.map(&:squish).reject(&:empty?).join("\n").first(DmVariant::BODY_MAX)
    end

    # The rendered blocks with every button made to work like the engine's own (see the header). Url buttons are numbered from 0 in document order; that
    # number is the k of the tracked address, and Dms::Content.block_link_target finds the button by it again.
    def wire(blocks, send, key)
      wired = blocks.deep_dup
      links = 0
      others = 0
      buttons(wired).each do |button|
        if link?(button)
          button["url"] = Notifications::Links.dm_block_click(send.token, links)
          button["action_id"] = "dm:#{key}:blink#{links}"
          links += 1
        else
          button["action_id"] = "dm:#{key}:#{button['action_id'].presence || "block#{others}"}"
          button["value"] = JSON.generate({ t: send.token, v: button["value"] })
          others += 1
        end
      end
      wired
    end

    # The buttons with a url, in document order (the k of a tracked address is a position in this list).
    def url_buttons(blocks) = buttons(blocks).select { |button| link?(button) }

    # What is wrong with a list of blocks, each as the end of a sentence about "Block Kit" (DmVariant shows them as its errors). Empty when nothing is. `key`
    # is the message's, for which presses Dms::ButtonHandler answers.
    def problems(blocks, key: nil)
      return [ "must be a list of blocks" ] unless blocks.is_a?(Array)

      list = []
      list << "can have at most #{MAX_BLOCKS} blocks (Slack allows 50, and room is kept for what is added around them)" if blocks.size > MAX_BLOCKS
      shapeless = blocks.index { |block| !(block.is_a?(Hash) && block["type"].is_a?(String)) }
      list << "block #{shapeless + 1} needs a \"type\"" if shapeless
      list << "is too long: at most #{MAX_SIZE} characters once written out" if JSON.generate(blocks).size > MAX_SIZE
      used = types(blocks)
      list << "has an input block, which only works in a form Slack opens (a modal), not in a message" if used.include?("input")
      (used & UNANSWERED).each { |type| list << "has a #{type}, but nothing answers it in a DM: use a button instead" }
      buttons(blocks).each do |button|
        next if link?(button) || ButtonHandler.answers?(key, button["action_id"])

        list << "has a button with no url (#{button_name(button)}), and nothing answers it in a DM: give it a url"
      end
      long = buttons(blocks).find { |button| JSON.generate(button["value"]).size > VALUE_MAX }
      list << "has a button value longer than #{VALUE_MAX} characters (#{button_name(long)})" if long
      list
    end

    def fill(node, values, key, owner)
      case node
      when Hash then node.to_h { |name, value| [ name, fill(value, values, name, node) ] }
      when Array then node.map { |item| fill(item, values, key, owner) }
      when String then Template.render(node, values, escape: mode(key, owner))
      else node
      end
    end

    # How a value is escaped where it sits: an address ("url" or any "..._url"), the text of a mrkdwn object, or anything else.
    def mode(key, owner)
      return :url if key.is_a?(String) && (key == "url" || key.end_with?("_url"))

      key == "text" && owner.is_a?(Hash) && owner["type"] == "mrkdwn" ? :slack : :none
    end

    def strings(node, found = [])
      case node
      when Hash then node.each_value { |value| strings(value, found) }
      when Array then node.each { |item| strings(item, found) }
      when String then found << node
      end
      found
    end

    def types(node, found = [])
      case node
      when Hash
        found << node["type"] if node["type"].is_a?(String)
        node.each_value { |value| types(value, found) }
      when Array then node.each { |item| types(item, found) }
      end
      found.uniq
    end

    def buttons(node, found = [])
      case node
      when Hash
        found << node if node["type"] == "button"
        node.each_value { |value| buttons(value, found) }
      when Array then node.each { |item| buttons(item, found) }
      end
      found
    end

    # A button pasted with a url, even one a {variable} leaves empty (it still goes through the tracked address, which then sends the player to the dashboard).
    def link?(button) = button["url"].is_a?(String)

    def button_name(button) = text_of(button["text"]).present? ? "\"#{text_of(button['text']).first(40)}\"" : "one with no text"

    def readable(block)
      case block["type"]
      when "header" then text_of(block["text"])
      when "section" then [ text_of(block["text"]), *Array(block["fields"]).map { |field| text_of(field) } ].compact_blank.join("\n")
      when "rich_text" then Array(block["elements"]).map { |part| rich_words(part) }.compact_blank.join("\n")
      when "context" then Array(block["elements"]).filter_map { |element| text_of(element) }.compact_blank.join(" ")
      end
    end

    def text_of(object) = object.is_a?(Hash) && object["text"].is_a?(String) ? object["text"] : nil

    # The words of one part of a rich_text block: its text elements joined (a list gives one line per item).
    def rich_words(part)
      return "" unless part.is_a?(Hash)
      return Array(part["elements"]).map { |item| rich_words(item) }.compact_blank.join("\n") if part["type"] == "rich_text_list"

      Array(part["elements"]).filter_map { |element| element["text"] if element.is_a?(Hash) && element["text"].is_a?(String) }.join
    end
    private_class_method :fill, :mode, :strings, :types, :buttons, :link?, :button_name, :readable, :text_of, :rich_words
  end
end
