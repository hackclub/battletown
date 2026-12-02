module Nps
  # Who can be asked, and who can be reached by Slack. Pure reads; nothing is written here. (When a prompt is DUE is
  # Nps::Cadence; this answers the two standing questions.)
  #
  # - `participant?`: finished onboarding and counts as a player: not staff, not a simulated player, not a listed tester
  #   (the same rule as every metric, User.analytics_included). Only participants are ever asked or pushed anywhere.
  # - `dm_reachable?`: a participant with a Slack id who is ACTIVE: at least `nps.active_minutes` of counted coded time on at
  #   least one of the last `nps.active_days` local days (today included, their own time zone), so dormant accounts are never
  #   messaged every few days. The person's own switch for the DM is checked by Notifications::Outbox.
  #
  # The prompt window is the local date the prompt became due (Cadence). It is part of the idempotency key, so a repeated scan
  # never queues a second message for one prompt.
  module Eligibility
    Result = Data.define(:eligible, :reason) do
      def eligible? = eligible
    end

    module_function

    def participant?(user) = user.present? && user.onboarded? && !Analytics.excluded?(user)

    def dm_check(user, now: Time.current, config: Config.current)
      return refuse(:not_reachable) unless participant?(user) && user.slack_id.present?

      today = Hours::Days.today(user, now: now)
      return refuse(:not_active) if active_dates(user, (today - (config.active_days - 1))..today, config).empty?

      Result.new(eligible: true, reason: nil)
    end

    def dm_reachable?(user, now: Time.current, config: Config.current) = dm_check(user, now: now, config: config).eligible?

    # Subject id and idempotency key for the prompt window `date`.
    def subject_id(date) = date.strftime("%Y%m%d").to_i

    def window_date(subject_id)
      Date.strptime(subject_id.to_s, "%Y%m%d")
    rescue ArgumentError, TypeError
      nil
    end

    def key(user, date) = "nps_prompt:#{user.id}:#{date.iso8601}"

    # Local dates in `range` on which the person counted at least `nps.active_minutes`.
    def active_dates(user, range, config)
      Hours::Totals.seconds_by_date(user, range).select { |_date, seconds| seconds >= config.active_seconds }.keys.sort
    end

    def refuse(reason) = Result.new(eligible: false, reason: reason)
  end
end
