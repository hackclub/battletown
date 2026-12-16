module Notifications
  # Answers a press of an answer button on a fixed notification (registered for the "notif" prefix in config/initializers/slack_interactions.rb).
  #
  # Actions, by action_id "notif:<kind>:<action>":
  #   notif:crew_join_request:accept | decline   answer a team join request, through Teams::Invites.decide! (what the dashboard's pop-up uses).
  #                                              Allowed for exactly the people the page allows: any member of the team (decide! checks it).
  #   notif:link_question:accept | decline       "Is this Hackatime project yours?", through Projects::LinkSuggestions (what the Link Hackatime projects pop-up uses).
  #                                              Only the person it was sent to may press it (SlackInteractions.require_clicker!).
  # After a press the message becomes one line (chat.update) with the buttons gone, except a "See your team" link after an accept. An answer that no longer
  # applies (already answered, too old, team full, the thing is gone) gets a short friendly line and no error. Pressing twice acts once.
  module ButtonHandler
    NOT_ACTIVE = "That button isn't active any more.".freeze

    module_function

    def call(action)
      _, kind, answer = action.action_id.to_s.split(":", 3)
      value = action.value.is_a?(Hash) ? action.value : {}
      case [ kind, answer ]
      when %w[crew_join_request accept], %w[crew_join_request decline] then crew_join_request(action, value, accept: answer == "accept")
      when %w[link_question accept], %w[link_question decline] then link_question(action, value, accept: answer == "accept")
      else update(action, NOT_ACTIVE)
      end
    end

    def crew_join_request(action, value, accept:)
      clicker = action.user
      request = TeamJoinRequest.includes(:user, :team).find_by(token: value["r"].to_s)
      return update(action, NOT_ACTIVE) unless clicker && request

      name = Message.slack_escape(Message.short(request.user.public_name))
      begin
        Teams::Invites.decide!(request: request, by: clicker, accept: accept)
      rescue Teams::Invites::AlreadyAnswered
        return update(action, already_answered(request.reload, name))
      rescue Teams::Crew::NotInCrew
        Rails.logger.info("notifications.button not_in_team")
        return nil # someone outside the team pressed a forwarded copy: nothing changes, the message stays
      rescue Teams::Crew::Error => error
        return update(action, error.message)
      end

      return update(action, "You accepted #{name} onto your team.", buttons: [ { label: Config.current.button_label("crew_join_request"), url: Links.crew_request(request) } ]) if accept

      update(action, "You declined #{name}.")
    end
    private_class_method :crew_join_request

    def already_answered(request, name)
      case request.status
      when "accepted" then "#{name} is already on your team."
      when "declined" then "That request was already declined."
      else "That request was already answered."
      end
    end
    private_class_method :already_answered

    def link_question(action, value, accept:)
      owner = User.find_by(id: value["u"])
      return update(action, NOT_ACTIVE) unless owner

      SlackInteractions.require_clicker!(action, owner.slack_id)
      suggestion = LinkSuggestion.find_by(id: value["s"], project_id: owner.projects.select(:id))
      return update(action, NOT_ACTIVE) unless suggestion

      project = suggestion.project
      name = Message.slack_escape(Message.short(suggestion.hackatime_project))
      begin
        if accept
          Projects::LinkSuggestions.accept!(suggestion)
          update(action, "Linked #{name} to #{Message.slack_escape(Message.short(project.display_name))}.")
        else
          Projects::LinkSuggestions.decline!(suggestion)
          update(action, "Got it, we won't ask about #{name} again.")
        end
      rescue Projects::LinkSuggestions::NotPending
        update(action, "You already answered that one.")
      rescue ActiveRecord::RecordInvalid
        update(action, "#{name} is already linked to one of your projects, so there's nothing to do here.")
      end
    end
    private_class_method :link_question

    # Replaces the message: one line and, when given, link buttons. Never raises on a Slack failure: the press already did its work.
    def update(action, text, buttons: [])
      blocks = [ { type: "section", text: { type: "mrkdwn", text: text } } ]
      if buttons.any?
        elements = buttons.each_with_index.map { |b, i| Dms::Content.link_button(b[:label], b[:url], action_id: "notif:done:link#{i}") }
        blocks << { type: "actions", elements: elements }
      end
      result = Slack.adapter.update_message(channel: action.channel, ts: action.message_ts, text: text, blocks: blocks)
      Rails.logger.warn("notifications.button update_failed code=#{result.error_code}") unless result.ok?
      nil
    end
    private_class_method :update
  end
end
