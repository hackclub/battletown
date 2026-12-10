module Dms
  module Pacing
    # What pacing adds around a message's own copy and buttons, kept in the send's `vars` under names that start with an underscore, so the wording and the
    # variants stay exactly as they are in admin:
    #
    #   _lead      one line above the copy (a delight folded in, or "you'll probably pass 5h tonight")
    #   _tail      one line below it (the streak line on a ship message)
    #   _buttons   extra buttons, by name (BUTTONS below), after the variant's own
    #   _offer     the "Only coin and streak alerts?" question and its two buttons (offered once to a tired player)
    #
    # Dms::Content reads these when it builds the message, so a retry or an edit builds the same thing.
    module Extras
      LEAD = "_lead".freeze
      TAIL = "_tail".freeze
      BUTTONS = "_buttons".freeze
      OFFER = "_offer".freeze

      OFFER_LINE = "Want only coin and streak alerts from now on?".freeze
      LATER_LABEL = "I'll ship later".freeze
      STOP_LABEL = "Stop reminding me".freeze
      COMMIT_LABEL = "Commit now".freeze
      OFFER_YES = "Only coin and streak alerts".freeze
      OFFER_NO = "Keep as is".freeze

      LINKS = { "commit_link" => [ COMMIT_LABEL, "commit_url" ] }.freeze
      ACTIONS = { "later" => LATER_LABEL, "stop_cycle" => STOP_LABEL }.freeze

      module_function

      # The copy with its lead, tail and offer line: one line each, no blank lines in between.
      def wrap(text, vars)
        [ vars[LEAD].presence, text, vars[TAIL].presence, (OFFER_LINE if vars[OFFER]) ].compact.join("\n")
      end

      # The same lines around a variant's pasted Block Kit (Dms::BlockKit): the lead as a section above the blocks, the tail and the offer line as one below.
      def around(blocks, vars)
        below = [ vars[TAIL].presence, (OFFER_LINE if vars[OFFER]) ].compact.join("\n")
        [ (section(vars[LEAD]) if vars[LEAD].present?), *blocks, (section(below) if below.present?) ].compact
      end

      def section(text) = { type: "section", text: { type: "mrkdwn", text: text } }

      def names(vars) = Array(vars[BUTTONS]).select { |name| LINKS.key?(name) || ACTIONS.key?(name) }

      # Block Kit buttons for what pacing adds. `base` is how many buttons the variant has (a tracked link's position counts on from there).
      def elements(send, key, base)
        vars = send.vars
        list = names(vars).each_with_index.filter_map do |name, offset|
          if LINKS.key?(name)
            label, field = LINKS.fetch(name)
            next unless vars[field].present?

            { type: "button", text: { type: "plain_text", text: label }, action_id: "dm:#{key}:#{name}", url: Notifications::Links.dm_click(send.token, base + offset) }
          else
            Content.action_button(ACTIONS.fetch(name), action_id: "dm:#{key}:#{name}", value: { t: send.token, v: vars["step"] })
          end
        end
        list.concat(offer_elements(send, key)) if vars[OFFER]
        list
      end

      def offer_elements(send, key)
        [ Content.action_button(OFFER_YES, action_id: "dm:#{key}:critical_only", value: { t: send.token, v: nil }),
          Content.action_button(OFFER_NO, action_id: "dm:#{key}:keep_alerts", value: { t: send.token, v: nil }) ]
      end

      # The address a tracked link beyond the variant's own buttons goes to (nil when `offset` is not one of ours).
      def link_target(send, offset)
        name = names(send.vars)[offset]
        return nil unless LINKS.key?(name)

        url = send.vars[LINKS.fetch(name).last].to_s
        uri = URI.parse(url)
        uri.is_a?(URI::HTTP) && uri.host.present? ? url : nil
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
