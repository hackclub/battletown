module Dms
  # The project-link nudge: a player who connected Hackatime but never linked a Hackatime project to a Battletown project gets one Slack DM naming the
  # Hackatime projects they have actually been coding on, each a button. A project must be the player's real Battletown project, so nothing is ever linked
  # until they tap it (Dms::ButtonHandler).
  #
  # A comfort-lane candidate for the decider (Dms::Pacing), at the first idle run after the project is seen. Reads the hours ledger only: no HTTP.
  #
  # Eligible: onboarded, a Hackatime connection that does not need reconnecting, no real Hackatime link, at most one project (so there is never a choice of
  # which project), and Hackatime hours in the last 3 local days. The candidates are their 3 Hackatime projects with the most time over the last 7 local
  # days, among those with hours in the last 3 days, leaving out any they answered "None of these" about. The offer goes through Dms::Engine.offer, so the
  # message's switch, cap on sends and the intro gate all apply. A question has up to three messages: the first, one the next morning (16 hours or more later, on another
  # local day) and a last one 3 days after the first. A tap on a button, or a click, ends it; so does linking a project. A new set of unlinked projects starts it again.
  module LinkNudge
    KEY = "project_link".freeze
    CANDIDATES = 3
    RECENT_DAYS = 3
    RANK_DAYS = 7

    module_function

    # A Dms::Pacing::Candidate (or nil). `state` is a Dms::Pacing::State.
    def candidate(state)
      user = state.user
      return nil unless user&.onboarded?

      names = candidates(user, now: state.now)
      return nil if names.empty?

      episode = Digest::SHA256.hexdigest(names.map { |entry| entry["name"] }.sort.join("|"))[0, 8]
      stage = next_stage(state, episode)
      return nil unless stage

      subject = "#{KEY}:#{episode}:b#{stage}"
      return nil if Engine.check(user: user, key: KEY, subject_key: subject, now: state.now).last

      Pacing::Candidate.build(key: KEY, lane: "comfort", need: :link, subject_key: subject, vars: vars(user, names), idle_only: true, bump: stage.positive?)
    end

    # 0 for the first message of this set of projects, 1 and 2 for the bumps, nil when it is not time (or it is over).
    def next_stage(state, episode)
      sends = DmSend.counted.where(user_id: state.user.id, dm_message_id: DmMessage.where(key: KEY).select(:id))
                    .where("subject_key LIKE ?", "#{KEY}:#{episode}:b%").order(:id).to_a
      return 0 if sends.empty?
      return nil if sends.size >= 3 || sends.any? { |send| Pacing::Fatigue.responded?(send) }

      first = sends.first
      at = first.sent_at || first.created_at
      local = ->(time) { time.in_time_zone(state.zone).to_date }
      case sends.size
      when 1 then 1 if state.now - at >= state.config.link_bump && local.call(state.now) > local.call(at)
      when 2 then 2 if state.now - at >= state.config.link_final
      end
    end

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
