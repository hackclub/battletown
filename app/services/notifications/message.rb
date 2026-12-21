module Notifications
  # Builds the text of one outbox row at send time (nothing is stored). Returns nil when the thing the message is
  # about is gone or no longer true (a suggestion already answered, a project that was shipped in the meantime, a ship
  # that is not in the expected state): the dispatcher then cancels the row instead of sending stale news.
  #
  # Templates live in config/notifications.yml with {placeholders}. Values are one line, shortened and escaped for
  # Slack (& < >), so a project name or a reviewer's note can never open a mention or a link.
  module Message
    REASON_MAX = 140
    NAME_MAX = 60
    PLACEHOLDER = /\{(\w+)\}/
    TODO_LIMIT = 5 # to-dos listed in a Slack message; the rest are on the ship page
    # A web address, however it is written: "[words](address)", "host (address)" (Ships::TodoText.plain) or bare. A cut never lands inside one.
    URL_SPAN = %r{\[[^\[\]]*\]\([^()\s]*\)|[^\s()]+ \(https?://[^()\s]+\)|https?://[^\s()<>\[\]]+}
    MARKDOWN_LINK = /\[([^\[\]]*)\]\([^()\s]*\)/

    module_function

    # The plain text alone (no buttons): Slack's notification and fallback text.
    def build(row, user, config: Config.current) = content(row, user, config: config)&.text

    # What the dispatcher sends: the text (a Dms::Content, the engine DMs' own text-and-blocks pair) and, under it, the buttons for the kind. A page is
    # always a button, never an address in the text.
    def content(row, user, config: Config.current)
      values = values_for(row, user)
      return nil if values.nil?

      template = values[:cutoff] ? config.template("#{row.kind}_cutoff") : config.template(row.kind)
      Dms::Content.with_buttons(render(template, values), buttons_for(row, user, values, config))
    end

    # Buttons by kind. The first link of a kind is its main action (primary). Answer buttons (team request, link question) go first and are handled by
    # ButtonHandler (prefix "notif"); their value says which row they answer and who they were sent to.
    def buttons_for(row, user, values, config)
      kind = row.kind
      return [] if values[:cutoff] # sent back by the double-claim cutoff: nothing to fix and ship again

      label = config.button_label(kind)
      link = values[:link]
      case kind
      when "crew_join_request"
        answer = { r: values[:request_token], u: user.id }
        [ Dms::Content.action_button("Accept", action_id: "notif:crew_join_request:accept", value: answer, style: "primary"),
          Dms::Content.action_button("Decline", action_id: "notif:crew_join_request:decline", value: answer),
          Dms::Content.link_button(label, link, action_id: "notif:crew_join_request:open") ]
      when "link_question"
        answer = { s: row.subject_id, u: user.id }
        [ Dms::Content.action_button("Yes, link it", action_id: "notif:link_question:accept", value: answer, style: "primary"),
          Dms::Content.action_button("No", action_id: "notif:link_question:decline", value: answer) ]
      else
        buttons = [ Dms::Content.link_button(label, link, action_id: "notif:#{kind}:open", style: "primary") ]
        buttons << Dms::Content.link_button(config.button_label("verify"), ShopHelper::VERIFY_URL, action_id: "notif:#{kind}:verify") if values[:verify]
        buttons
      end
    end

    def render(template, values)
      template.gsub(PLACEHOLDER) { slack_escape(values.fetch(Regexp.last_match(1).to_sym, "").to_s) }
    end

    # nil means "do not send".
    def values_for(row, user)
      case row.kind
      when "daily_reminder" then { link: Links.dashboard }
      when "link_question" then link_question(row, user)
      when "ship_reminder", "ship_mvp" then ship_reminder(row, user)
      when "ship_approved" then ship_approved(row, user)
      when "ship_rejected" then ship_rejected(row, user)
      when "ship_changes_needed" then ship_changes_needed(row, user)
      when "order_shipped" then order_status(row, user, %w[shipped fulfilled])
      when "order_fulfilled" then order_status(row, user, %w[fulfilled])
      when "order_cancelled" then order_status(row, user, %w[cancelled])
      when "order_refunded" then order_status(row, user, %w[refunded])
      when "returning_nudge" then returning_nudge(row, user)
      when "crew_join_request" then crew_join_request(row, user)
      end
    end

    # An order message: the item name, a link to the in-app order page and (for a cancel or refund) the coins that came back. Only
    # while the order is still in a status the message is true for. NEVER the tracking number, a reason code or a staff note: the
    # page behind the link shows the buyer what they may see.
    def order_status(row, user, statuses)
      order = user.orders.find_by(id: row.subject_id, status: statuses)
      return nil unless order

      refund_note = order.coins.positive? && %w[cancelled refunded].include?(order.status) ? " Your #{coins_text(order.coins)} are back." : ""
      { item: short(order.display_name), refund_note: refund_note, link: Links.order(order) }
    end

    # A team join request, to a member of the crew: who asked (their display name) and a signed link to the confirm page. Only while it is still
    # open and the person is still in that crew. Nothing about the asker but the name they show other players.
    def crew_join_request(row, user)
      request = TeamJoinRequest.pending.includes(:user).find_by(id: row.subject_id)
      return nil unless request && Features.enabled?(:team) && TeamMembership.exists?(user_id: user.id, team_id: request.team_id)

      { name: short(request.user.public_name), link: Links.crew_request(request), request_token: request.decision_token }
    end

    def coins_text(amount) = "#{amount} #{amount == 1 ? 'coin' : 'coins'}"

    def link_question(row, user)
      suggestion = LinkSuggestion.pending.find_by(id: row.subject_id)
      project = suggestion && user.projects.find_by(id: suggestion.project_id)
      return nil unless project

      { project: short(project.display_name), hackatime_project: short(suggestion.hackatime_project), link: Links.projects }
    end

    def ship_reminder(row, user)
      project = user.projects.find_by(id: row.subject_id)
      threshold = ShipReminders.threshold_seconds(row.kind)
      return nil unless project && Ships::Window.call(project, simulated: false).seconds >= threshold # real time only (StaffSimulation)

      { project: short(project.display_name), hours: hours_text(threshold), link: Links.ship_form(project.id) }
    end

    def ship_approved(row, user)
      ship = user.ships.find_by(id: row.subject_id, status: "approved")
      return nil unless ship

      # Flag `earning_boosts` off: one total and no breakdown, exactly as before.
      return { project: short(ship.project.display_name), hours: hours_text(ship.approved_seconds), coins: ship.coin_breakdown[:total], reduction: reduction_text(ship), breakdown: "",
               unlock_note: unlock_note(user), reviewer_message: approval_message_text(ship), next_time: next_time_text(ship), verify: verify_prompt?(user), link: Links.ship(ship) } unless Features.enabled?(:earning_boosts)

      breakdown = ship.coin_lines
      { project: short(ship.project.display_name), hours: hours_text(ship.approved_seconds), coins: breakdown[:earned], reduction: reduction_text(ship),
        breakdown: breakdown_text(ship, user, breakdown), unlock_note: unlock_note(user), reviewer_message: approval_message_text(ship), next_time: next_time_text(ship), verify: verify_prompt?(user), link: Links.ship(ship) }
    end

    # What the reviewer wrote when approving, as its own paragraph at the end of the Slack message: "\n\nA reviewer said: \"the words\"". Empty when they
    # wrote nothing. The words are whole (a short message is the point of the DM) and are escaped like every value (`render`), so they can't open a mention or a link.
    def approval_message_text(ship)
      ship.approval_message.present? ? "\n\n#{Ship::APPROVAL_MESSAGE_LEAD_IN} \"#{ship.approval_message}\"" : ""
    end

    # What the reviewer asked for next time when approving, as the last paragraph of the Slack message: "\n\nFor next time:\n- one\n- two". Empty when they asked for
    # nothing. A break inside one to-do is a space here (a DM is plain lines), and the words are escaped like every value.
    def next_time_text(ship)
      todos = Ships::ReviewerNotes.next_time(ship)
      todos.any? ? "\n\nFor next time:\n#{todos.map { |todo| "- #{todo.squish}" }.join("\n")}" : ""
    end

    # The coins of an approved ship, line by line, so each boost is seen landing: [["base", 40], ["streak bonus", 8], ["team bonus", 3]]. A boost that paid
    # nothing has no line. The base always has one.
    def breakdown_lines(breakdown)
      [ [ "base", breakdown[:base] ], [ "streak bonus", breakdown[:bonus] ], [ "team bonus", breakdown[:crew] ], [ "quest bonus", breakdown[:quest] ] ]
        .select { |label, amount| label == "base" || amount.positive? }
    end

    # True while the team bonus is still to come for this ship: the team flag is on, the player is in a team, and Teams::PayShip has not written its
    # decision yet (it waits for the ship's last day to settle).
    def crew_bonus_pending?(ship, user)
      Features.enabled?(:team) && TeamMembership.exists?(user_id: user.id) && !TeamPayout.exists?(ship_id: ship.id)
    end

    # " That is 40 base + 8 streak bonus + 3 team bonus." (one sentence, for the Slack message), with a note when the team bonus is still on its way.
    def breakdown_text(ship, user, breakdown = ship.coin_lines)
      lines = breakdown_lines(breakdown)
      text = lines.size > 1 ? " That is #{lines.map { |label, amount| "#{amount} #{label}" }.join(' + ')}." : ""
      text += " Your team bonus is paid once your days have settled." if crew_bonus_pending?(ship, user)
      text
    end

    def ship_rejected(row, user)
      ship = user.ships.find_by(id: row.subject_id, status: "rejected")
      return nil unless ship

      { project: short(ship.project.display_name), reason: sentence(ship.rejection_reason), link: Links.ship(ship) }
    end

    # Changes needed: the to-dos one to a line ("\u2022 one", "\u2022 two", then "\u2026and 2 more on your ship page." on its own line), or the reviewer's words when they wrote free
    # text; the link opens "Fix and ship again".
    def ship_changes_needed(row, user)
      ship = user.ships.find_by(id: row.subject_id, status: "changes_needed")
      return nil unless ship

      { project: short(ship.project.display_name), reason: changes_text(ship, cutoff: Ships::DoubleClaimFloor.returned?(ship)), link: Links.fix_ship(ship), cutoff: Ships::DoubleClaimFloor.returned?(ship) }
    end

    # `cutoff`: the one standard to-do of a ship the double-claim cutoff returned, said whole (the DM has no button to the ship page for it).
    def changes_text(ship, cutoff: false)
      notes = Ships::ReviewerNotes.for(ship)
      return sentence(notes.quote) if notes.todos.empty?

      lines = notes.todos.first(TODO_LIMIT).map { |todo| "\u2022 #{clip(Ships::TodoText.plain(todo.to_s.squish.gsub(MARKDOWN_LINK, '\\1')), cutoff ? Ship::REASON_MAX : REASON_MAX)}" }
      more = notes.todos.size - TODO_LIMIT
      lines << "\u2026and #{more} more on your ship page." if more.positive?
      lines.join("\n")
    end

    # Only while the `returning` flag is on, only while the idle period it was queued for is still the current one, and
    # not once the person has coded today (they are already back).
    def returning_nudge(row, user)
      return nil unless Features.enabled?(:returning)

      last_on = ReturningNudges.last_active_on(user)
      return nil unless last_on && ReturningNudges.subject_for(last_on) == row.subject_id
      return nil if ReturningNudges.back_today?(user, Time.current)

      { boost_days: Game::ReturningBoost.config.boost_days, link: Links.dashboard }
    end

    # " Your coins unlock when ..." for Slack: the sentence below with a space before it, or "" for someone who can spend.
    # The Slack version has no address in it: the verify page is a button (verify_prompt?).
    def unlock_note(user) = unlock_text(user, address: false).then { |text| text ? " #{text}" : "" }

    # True when the unlock note tells the person to verify their identity, which Slack answers with a "Verify your identity" button.
    def verify_prompt?(user)
      %i[ready not_eligible stale].exclude?(user.spend_state) && !user.verification_ineligible? && !user.verification_pending?
    end

    # What the player is told about spending their approved coins, from their spend state (the same states the ship page's note shows: not verified,
    # pending, can't be verified, not eligible, needs a recheck). Nil when they can spend. One plain sentence or two.
    def unlock_text(user, address: true)
      case user.spend_state
      when :ready then nil
      when :not_eligible then "Your coins are saved, but prizes are only available to people who qualify for Hack Club YSWS programs. #{Eligibility::Config.current.help_line}"
      when :stale then "#{Shop::NeedsRecheck::TEXT} Your coins are saved and you keep earning."
      else
        if user.verification_ineligible? then "Your Hack Club account can't be verified for this program right now. Your coins are saved and you keep earning. Ask us in #{Support.where_to_ask} and we'll help."
        elsif user.verification_pending? then "Your coins unlock when Hack Club finishes checking your identity. You keep earning in the meantime."
        else "Your coins unlock when you verify your identity with Hack Club#{address ? " (#{ShopHelper::VERIFY_URL})" : ''}. You keep earning in the meantime."
        end
      end
    end

    # " You coded 5 hours and the reviewer approved 4: the reason." when the approved time is less than the coded time, else "". `reason` is shortened
    # on a word (never a link) for Slack; the email passes it whole.
    def reduction_text(ship, reason: sentence(ship.approved_hours_reason))
      return "" unless ship.approved_seconds.to_i < ship.coded_seconds.to_i

      " You coded #{hours_text(ship.coded_seconds)} hours and the reviewer approved #{hours_text(ship.approved_seconds)}#{ship.approved_hours_reason.present? ? ": #{reason}" : "."}"
    end

    # 5, 2.5 (never 5.0).
    def hours_text(seconds)
      hours = (seconds / 3600.0).round(1)
      hours == hours.to_i ? hours.to_i.to_s : hours.to_s
    end

    def short(text) = clip(text.to_s.squish, NAME_MAX)

    # A full stop after the line, unless it already ends in punctuation, in an ellipsis (a cut line) or in an address.
    def sentence(text)
      line = clip(text.to_s.squish, REASON_MAX)
      line.match?(/[.!?\u2026]\z/) || line.match?(/#{URL_SPAN}\z/) ? line : "#{line}."
    end

    # `text` cut to at most `max` characters with an ellipsis, like String#truncate, but never through a web address: a cut that would land inside one
    # is made before it (a line that starts with an address keeps the address whole).
    def clip(text, max)
      return text if text.length <= max

      cut = max - 1
      span = text.to_enum(:scan, URL_SPAN).map { Regexp.last_match }.find { |m| m.begin(0) < cut && cut < m.end(0) }
      return "#{text[0, span.end(0)]}\u2026" if span && span.begin(0).zero?

      cut = span.begin(0) if span
      "#{text[0, cut].rstrip}\u2026"
    end

    def slack_escape(text) = text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
  end
end
