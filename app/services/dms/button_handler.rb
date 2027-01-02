module Dms
  # Answers a press of an engine DM's action button (registered for the "dm" prefix in config/initializers/slack_interactions.rb). The button's value is
  # {"t": <dm_send token>, "v": <value>} (Dms::Content). The DmSend says whose DM it was; the press only counts when that person pressed it
  # (SlackInteractions.require_clicker!). The message is then changed in place (chat.update) to say what happened, with the buttons gone.
  #
  # Actions, by action_id "dm:<message key>:<action>":
  #   dm:project_link:confirm_1 .. confirm_3  link that one Hackatime project (candidate number v, from the DM's own list) as the player's Battletown project
  #   dm:project_link:none                    decline all three, so they are not offered again
  #   dm:intro:unsubscribe                    stop every nudge: engine DMs and the daily reminder (User#mute_dms!)
  # Anything else, or anything that no longer applies (already linked another way, muted, an old or unknown button), gets a short neutral note and no error.
  # Pressing a button twice acts once.
  module ButtonHandler
    LINK_METHOD = "confirmed".freeze
    NOT_ACTIVE = "That button isn't active any more.".freeze
    OWN_ACTIONS = { LinkNudge::KEY => %w[confirm none], Intro::KEY => %w[unsubscribe], GettingStarted::KEY => [ GettingStarted::ACTION ] }.freeze
    PACING_ACTIONS = [ Pacing::ShipLadder::LATER, Pacing::ShipLadder::STOP, "critical_only", "keep_alerts" ].freeze

    module_function

    def call(action)
      value = action.value
      token = value.is_a?(Hash) ? value["t"] : nil
      return Rails.logger.info("dms.button no_token") if token.blank? # a tracked link button also reports its click here: nothing to do

      send = DmSend.includes(:dm_message, :user).find_by(token: token.to_s)
      return update(action, text: NOT_ACTIVE) unless send

      SlackInteractions.require_clicker!(action, send.user.slack_id)
      parts = action.action_id.to_s.split(":", 3)
      return update(action, text: NOT_ACTIVE) unless parts[1] == send.dm_message.key

      kind = parts[2].to_s
      return getting_started(send, action, kind, value["v"]) if send.dm_message.key == GettingStarted::KEY

      send.with_lock do
        send.update!(acted_at: send.acted_at || Time.current, action: kind.sub(/_\d+\z/, "").first(60))
        dispatch(send, action, kind, value["v"])
      end
    end

    # The getting-started conversation does its own bookkeeping and locks the row only briefly (its check calls Hackatime, which must not happen under a lock).
    def getting_started(send, action, kind, target)
      answered = kind.sub(/_\d+\z/, "") == GettingStarted::ACTION && GettingStarted.press(send, action, target)
      update(action, text: NOT_ACTIVE) unless answered
    end
    private_class_method :getting_started

    def dispatch(send, action, kind, value)
      case [ send.dm_message.key, kind.sub(/_\d+\z/, "") ]
      when [ LinkNudge::KEY, "confirm" ] then confirm(send, action, value)
      when [ LinkNudge::KEY, "none" ] then none(send, action)
      when [ Intro::KEY, "unsubscribe" ] then unsubscribe(send, action)
      else pacing_action(send, action, kind.sub(/_\d+\z/, ""))
      end
    end
    private_class_method :dispatch

    # Whether a press of "dm:<key>:<kind>" does something here: what .dispatch and .pacing_action answer (keep the three in step). Dms::BlockKit refuses a
    # pasted button without a url that nothing would answer.
    def answers?(key, kind)
      kind = kind.to_s.sub(/_\d+\z/, "")
      PACING_ACTIONS.include?(kind) || OWN_ACTIONS.fetch(key.to_s, []).include?(kind)
    end

    # The buttons pacing adds to a message (Dms::Pacing::Extras): snooze or stop a ship cycle's reminders, and the critical-only offer.
    def pacing_action(send, action, kind)
      case kind
      when Pacing::ShipLadder::LATER
        update(action, text: "Got it, I'll check back in #{Pacing::Config.current.snooze.in_hours.to_i} hours.", buttons: [ dashboard_button ])
      when Pacing::ShipLadder::STOP
        update(action, text: "Okay, no more reminders about this ship.", buttons: [ dashboard_button ])
      when "critical_only"
        send.user.update_columns(dm_critical_only_at: Time.current)
        update(action, text: "Done. I'll only message you about coins and streaks. Change this any time in Settings.", buttons: [ { label: "Settings", url: Notifications::Links.settings } ])
      when "keep_alerts"
        update(action, text: "Okay, keeping things as they are.", buttons: [ dashboard_button ])
      else update(action, text: NOT_ACTIVE)
      end
    end
    private_class_method :pacing_action

    def confirm(send, action, index)
      user = send.user
      return linked_message(send, action) if send.converted_at # a second tap
      return update(action, text: NOT_ACTIVE) if user.dm_muted_at

      entry = Array(send.vars["candidates"])[Integer(index.to_s, 10)] if index.to_s.match?(/\A\d\z/)
      name = entry.is_a?(Hash) ? entry["name"].to_s : ""
      return update(action, text: NOT_ACTIVE) if name.empty?
      return update(action, text: "You already have a Hackatime project linked, so there's nothing to do here.", buttons: [ dashboard_button ]) if user.hackatime_links.real.exists?

      result = link(user, name)
      return update(action, text: "That one couldn't be linked from here. Pick it on your dashboard instead.", buttons: [ dashboard_button ]) unless result

      send.update!(converted_at: Time.current)
      linked_message(send, action, name: name)
    end
    private_class_method :confirm

    # The same words for the first tap and any later one.
    def linked_message(send, action, name: nil)
      name ||= Array(send.vars["candidates"]).filter_map { |entry| entry["name"] if entry.is_a?(Hash) }.find { |candidate| linked?(send.user, candidate) }
      update(action, text: name ? "Linked #{escape(name)} to Battletown ✓ Your hours count from here." : "You're all set ✓ Your hours count from here.",
                     buttons: [ dashboard_button ])
    end
    private_class_method :linked_message

    def linked?(user, name) = user.hackatime_links.real.exists?(hackatime_project: name)
    private_class_method :linked?

    # Makes the player's project and link, or links to their one existing project. True when the name is linked afterwards.
    def link(user, name)
      return true if linked?(user, name)

      projects = user.projects.order(:id).to_a
      return false if projects.size > 1

      result = if projects.empty?
        Projects::Create.call(user: user, attributes: {}, hackatime_names: [ name ], link_method: LINK_METHOD)
      else
        Projects::LinkHackatime.call(project: projects.first, user: user, project_name: nil, hackatime_names: [ name ], link_method: LINK_METHOD)
      end
      result.ok?
    end
    private_class_method :link

    def none(send, action)
      user = send.user
      Array(send.vars["candidates"]).each do |entry|
        next unless entry.is_a?(Hash) && entry["name"].present?

        user.projects.each { |project| Projects::LinkSuggestions.remember_decline!(project, entry["name"]) }
      end
      update(action, text: "Got it, we won't ask about those.", buttons: [ { label: "Pick a project on your dashboard", url: Notifications::Links.dashboard } ])
    end
    private_class_method :none

    def unsubscribe(send, action)
      send.user.mute_dms!(send)
      update(action, text: "You're unsubscribed, daily reminders included. I'll only message you about your ships, orders and team. Turn Battletown DMs back on any time in Settings.", buttons: [ { label: "Settings", url: Notifications::Links.settings } ])
    end
    private_class_method :unsubscribe

    def dashboard_button = { label: "Open your dashboard", url: Notifications::Links.dashboard }
    private_class_method :dashboard_button

    def escape(text) = text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    private_class_method :escape

    # Replaces the message: one line, and (when given) one link button. Never raises on a Slack failure: the press already did its work. (Public: the
    # getting-started conversation says "not active" the same way.)
    def update(action, text:, buttons: [])
      blocks = [ { type: "section", text: { type: "mrkdwn", text: text } } ]
      if buttons.any?
        blocks << { type: "actions", elements: buttons.map { |button| { type: "button", text: { type: "plain_text", text: button[:label] }, url: button[:url] } } }
      end
      result = Notifications::Slack.adapter.update_message(channel: action.channel, ts: action.message_ts, text: text, blocks: blocks)
      Rails.logger.warn("dms.button update_failed code=#{result.error_code}") unless result.ok?
      nil
    end
  end
end
