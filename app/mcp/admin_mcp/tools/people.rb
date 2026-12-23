module AdminMcp::Tools::People
  # The staff user list (/admin/users, AdminUsers::Directory): no email, Slack id or Hack Club Auth id is ever shown.
  class FindPeople < AdminMcp::Tool
    reads "find_people", "Find people",
          "People as the staff user list shows them: user id, display name, verification, YSWS eligibility, onboarded, sign-up date, coin balance, coded " \
          "hours and last coded day. No email or other contact. q searches the field `by` names: name (part of the display name), or slack_id, hca_uid or " \
          "email (exact; matched, never shown). Staff and testers are included. Answers { total, page, pages, people }; get_person opens one.",
          { q: { type: "string", maxLength: 254, description: "What to search for." },
            by: { type: "string", enum: AdminUsers::Directory::SEARCH_FIELDS, description: "Which field q searches. Default name." },
            onboarded: { type: "string", enum: %w[yes no] }, verified: { type: "string", enum: %w[yes no] }, eligible: { type: "string", enum: %w[yes no] },
            sort: { type: "string", enum: AdminUsers::Directory::SORTS.keys, description: "Default newest." },
            page: { type: "integer", minimum: 1, description: "Page of #{AdminPager::PER_PAGE}." } }

    def self.run(args, _caller)
      result = AdminUsers::Directory.call(args.slice(:q, :by, :onboarded, :verified, :eligible, :sort, :page).transform_values(&:to_s))
      { total: result.totals.users, page: result.pager.page, pages: result.pager.pages,
        people: result.rows.map { |row| row.to_h.merge(hours: AdminMcp::Present.hours(row.seconds)).except(:seconds) } }
    end

    # The search words are never kept in the audit row: they can be an email.
    def self.audit_extra(args) = { "searched_by" => (args[:by].presence_in(AdminUsers::Directory::SEARCH_FIELDS) if args[:q].present?) }.compact
  end

  # One person's admin page (AdminUsers::Profile). Opening it writes `user_viewed`, as the page does.
  class GetPerson < AdminMcp::Tool
    LIST = 20

    reads "get_person", "Get one person",
          "One person as their admin page shows them: name, verification and eligibility, sign-up and onboarding, time zone, coin balance and what they " \
          "may spend, Hackatime connection, streak, coded hours by day (last weeks), projects with their ships, the coin ledger, orders, staff notes and " \
          "the staff audit trail about them. Email, Slack id and Hack Club Auth id only with contact: true; ask for them only when the task needs them. " \
          "Opening a person is written to the audit trail as user_viewed, as the page does.",
          { user_id: { type: "integer", description: "The user id." },
            contact: { type: "boolean", description: "Also the email, Slack id and Hack Club Auth id. Default false." } },
          required: %w[user_id]

    def self.audit_extra(args) = { "contact" => args[:contact] == true }

    def self.run(args, caller)
      user = User.find(args[:user_id])
      AdminAudit.record_once!(actor: caller.user, action: "user_viewed", subject: user, within: AdminUsers::Config.current.view_audit_window)
      profile = AdminUsers::Profile.new(user)
      answer = {
        id: user.id, display_name: user.display_name.presence, staff: user.admin?, verification_status: user.verification_status, ysws_eligible: user.ysws_eligible,
        signed_up_on: user.signed_up_on, onboarded_at: user.onboarded_at, time_zone: user.time_zone, coins: profile.balance, spend_state: profile.spend_state,
        hackatime: profile.hackatime.to_h, github_connected: user.github_connection.present?, extras: profile.extras,
        streak: profile.streak&.then { { date: it.local_date, goal_streak: it.goal_streak, goal_met: it.goal_met, freeze_available: it.freeze_available } },
        hours_by_day: profile.hours_by_day.map { { date: it.date, hours: AdminMcp::Present.hours(it.seconds), linked_hours: AdminMcp::Present.hours(it.linked_seconds), settled: it.settled } },
        projects: profile.projects.map do |project|
          AdminMcp::Present.project(project).except(:user).merge(ships: project.ships.reject(&:status_draft?).map { { id: it.id, status: it.status, submitted_at: it.submitted_at, coded_hours: AdminMcp::Present.hours(it.coded_seconds) } })
        end,
        ledger: profile.ledger.first(LIST).map { { at: it.created_at, kind: it.kind, amount: it.amount, reference: it.reference_type && "#{it.reference_type} #{it.reference_id}" } },
        orders: profile.orders.map { AdminMcp::Present.order(it).except(:user) },
        notes: profile.notes.map { { at: it.created_at, by: AdminMcp::Present.staff(it.author), text: it.body } },
        audit: profile.audit_events.first(LIST).map { AdminMcp::Present.audit_event(it) }
      }
      answer[:contact] = { email: user.email, slack_id: user.slack_id, hca_uid: user.hca_uid } if args[:contact] == true
      answer
    end
  end
end
