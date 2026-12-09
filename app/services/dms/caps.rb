module Dms
  # The global limits on engine DMs, from Save Point's rules (its retention reports found the volume, not the copy, drove people to stop messages):
  # no DM within an hour of the last one, at most one per local day, at most five in any rolling seven days. They apply to messages that
  # `counts_toward_caps`, and count every offer of such a message that was queued, sent or held out (a held-out offer counts so the comparison group
  # meets the same limits as everyone else; test sends never count). The day is the person's own (their time zone, UTC when they have none).
  module Caps
    GAP = 1.hour
    PER_DAY = 1
    PER_WEEK = 5
    WEEK = 7.days

    module_function

    # nil when another DM may go now, otherwise the reason: :gap_cap, :daily_cap or :weekly_cap.
    def blocked_by(user, now: Time.current)
      offers = DmSend.counted.joins(:dm_message).where(user_id: user.id, dm_messages: { counts_toward_caps: true })
      last = offers.maximum(Arel.sql(DmSend::STAMP))
      return :gap_cap if last && last > now - GAP
      return :daily_cap if offers.where("#{DmSend::STAMP} >= ?", day_start(user, now)).count >= PER_DAY
      return :weekly_cap if offers.where("#{DmSend::STAMP} > ?", now - WEEK).count >= PER_WEEK

      nil
    end

    def day_start(user, now)
      zone = ActiveSupport::TimeZone[user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
      now.in_time_zone(zone).beginning_of_day
    end
  end
end
