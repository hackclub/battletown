module Dms
  # The project-link nudge: a player who connected Hackatime but never linked a Hackatime project to a Battletown project gets one Slack DM naming the
  # Hackatime projects they have actually been coding on, each a button. A project must be the player's real Battletown project, so nothing is ever linked
  # until they tap it (Dms::ButtonHandler).
  #
  # Run after a Hackatime sync (Dms::AfterSync). Reads the hours ledger only: no HTTP.
  #
  # Eligible: onboarded, a Hackatime connection that does not need reconnecting, no real Hackatime link, at most one project (so there is never a choice of
  # which project), and Hackatime hours in the last 3 local days. The candidates are their 3 Hackatime projects with the most time over the last 7 local
  # days, among those with hours in the last 3 days, leaving out any they answered "None of these" about. The offer goes through Dms::Engine.offer, so the
  # message's switch, cooldown, cap on sends and the intro gate all apply; the subject is the local week, so at most one offer a week.
  module LinkNudge
    KEY = "project_link".freeze
    CANDIDATES = 3
    RECENT_DAYS = 3
    RANK_DAYS = 7

    module_function

    # The DmSend (or nil, as Engine.offer does).
    def call(user, now: Time.current)
      return nil unless user&.onboarded?

      names = candidates(user, now: now)
      return nil if names.empty?

      today = Hours::Days.today(user.time_zone, now: now)
      Engine.offer(user: user, key: KEY, subject_key: "#{KEY}:#{user.id}:#{today.cwyear}-W#{today.cweek}", vars: vars(user, names), now: now)
    end

    # [{ "name" =>, "seconds" => }, ...] best first; empty when the player is not eligible.
    def candidates(user, now: Time.current)
      return [] unless eligible?(user)

      today = Hours::Days.today(user.time_zone, now: now)
      rows = HourEntry.where(user_id: user.id, source: "hackatime").where.not(hackatime_project: nil)
      recent = rows.where(local_date: (today - (RECENT_DAYS - 1))..today).distinct.pluck(:hackatime_project)
      return [] if recent.empty?

      skip = declined(user)
      totals = rows.where(local_date: (today - (RANK_DAYS - 1))..today, hackatime_project: recent).group(:hackatime_project).sum(:seconds)
      totals.reject { |name, seconds| seconds <= 0 || skip.include?(name) }
            .sort_by { |name, seconds| [ -seconds, name ] }.first(CANDIDATES).map { |name, seconds| { "name" => name, "seconds" => seconds } }
    end

    def eligible?(user)
      connection = user.hackatime_connection
      connection.present? && !connection.needs_reconnect? && user.hackatime_links.real.none? && user.projects.count <= 1
    end

    # The values the copy and its buttons are filled from. `candidates` is what the button handler reads back; c1_name, c1_hours ... fill the labels (a
    # missing one drops its optional button). `goal` reads "*Prize*" or "your prize", so the one variant always renders.
    def vars(user, names)
      prize = user.prize_key.present? ? Prize.find(user.prize_key) : nil
      values = { "goal" => prize ? "*#{prize.name}*" : "your prize", "candidates" => names }
      names.each_with_index do |entry, index|
        values["c#{index + 1}_name"] = entry["name"]
        values["c#{index + 1}_hours"] = hours_label(entry["seconds"])
      end
      values
    end

    def hours_label(seconds)
      hours = (seconds / 3600.0).round(1)
      hours == hours.to_i ? hours.to_i.to_s : hours.to_s
    end

    # Names the player has said "None of these" about, from earlier offers of this message, and any declined suggestion on their project.
    def declined(user)
      answered = DmSend.where(user_id: user.id, action: "none", dm_message_id: DmMessage.where(key: KEY).select(:id))
      names = answered.flat_map { |send| Array(send.vars["candidates"]).map { |entry| entry["name"] } }
      names + LinkSuggestion.where(project_id: user.projects.select(:id), state: "declined").pluck(:hackatime_project)
    end
    private_class_method :declined
  end
end
