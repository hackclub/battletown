module Dms
  # Marks `dm_sends.converted_at` when the goal of an engine DM happened, in one place, for every DM that has a goal. Runs first in Dms::AfterSync, so a
  # player who just did the thing is marked on the sync that saw it. Held-out rows are marked by the same rules as sent ones: the comparison group's "did
  # the same thing" is what the admin A/B numbers need. It reads DmSend.counted (held out, queued or sent; never test sends), whether or not the message is
  # still switched on, and only offers made in the last few days (a goal is judged within two days at most).
  #
  #   cheer           the player's day counts again on the NEXT local day after the cheer's day (vars["date"])
  #   streak_saver    the day the saver was offered for (vars["date"]) counts
  #   plugin_setup    the first Hackatime hour entry recorded within 48 hours after the offer (converted_at is when it was recorded); getting_started the same
  #   milestone_*     the click on the DM's button (clicked_at): they have no other goal
  #
  # A goal reached too late is never marked (a cheer is not converted by a day two days later). Marking is once: a row that has converted_at is left alone.
  module Conversions
    CHEER = "cheer".freeze
    STREAK_SAVER = "streak_saver".freeze
    PLUGIN_SETUP = "plugin_setup".freeze
    MILESTONES = %w[milestone_first_session milestone_halfway].freeze
    GETTING_STARTED = Dms::GettingStarted::KEY
    KEYS = ([ CHEER, STREAK_SAVER, PLUGIN_SETUP, GETTING_STARTED ] + MILESTONES).freeze

    LOOKBACK = 5.days
    PLUGIN_WINDOW = 48.hours

    module_function

    # The number of rows marked.
    def call(user, now: Time.current)
      rows = DmSend.counted.joins(:dm_message).includes(:dm_message)
                   .where(user_id: user.id, converted_at: nil, dm_messages: { key: KEYS })
                   .where("#{DmSend::STAMP} > ?", now - LOOKBACK).to_a
      return 0 if rows.empty?

      today = Hours::Days.today(user.time_zone, now: now)
      rows.count { |row| convert(user, row, today, now) }
    end

    def convert(user, row, today, now)
      at = case row.dm_message.key
      when CHEER then cheer_goal(user, row, today, now)
      when STREAK_SAVER then saver_goal(user, row, today, now)
      when PLUGIN_SETUP, GETTING_STARTED then plugin_goal(user, row)
      else row.clicked_at
      end
      return false unless at

      row.update!(converted_at: at)
      true
    end
    private_class_method :convert

    def cheer_goal(user, row, today, now)
      day = offered_on(row)
      return nil unless day && day + 1 <= today

      now if CountedDay.counted?(user, day + 1)
    end
    private_class_method :cheer_goal

    def saver_goal(user, row, today, now)
      day = offered_on(row)
      return nil unless day && day <= today

      now if CountedDay.counted?(user, day)
    end
    private_class_method :saver_goal

    def plugin_goal(user, row)
      from = row.sent_at || row.created_at
      HourEntry.where(user_id: user.id, source: "hackatime").where(recorded_at: (from + 1.second)..(from + PLUGIN_WINDOW)).minimum(:recorded_at)
    end
    private_class_method :plugin_goal

    # The local date the offer was made for, kept in the snapshot as an ISO string.
    def offered_on(row)
      Date.iso8601(row.vars["date"].to_s)
    rescue ArgumentError
      nil
    end
    private_class_method :offered_on
  end
end
