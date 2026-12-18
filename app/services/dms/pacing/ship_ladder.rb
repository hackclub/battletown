module Dms
  module Pacing
    # Ship urgency, the first critical lane (section 2.2). Three steps tied to the SHIP CLOCK (coding since the last ship), never to the wall clock, because that is
    # what costs coins. The LINE is where the coin rate starts to fall (game.yml: 5h for a normal ship, 10h for a first one, read through Game::Config).
    #
    #   1 heads-up    the dashboard says ship (the clock reaches 4.5h, NextStep::LONG_WINDOW)   "ship_reminder_dm"
    #   2 last call   the time left at the full rate is at most the player's typical session (kept between 30 and 60 minutes), and never before 15 minutes
    #                 after the heads-up point, so the steps stay in order whatever the line is   "ship_last_call" (step one's message while that one is off)
    #   3 it's costing the clock is past the line and unshipped            "ship_costing" (step one's message while that one is off)
    #
    # Only the highest due step is sent; the ones below it are skipped, never queued. A step has one message per ship cycle (the subject names the step). A new session
    # after an away gap sends the best step again (the return trigger), but only if the step's own message went out BEFORE that session began, and only once per cycle.
    # One message per thing: when a new session begins and the step's card is still live in Slack, the card is edited in place with the new numbers (Living.refresh,
    # every run of the decider, no notification) and nothing new is sent; only when no live card is left does the return send a new message (counted like any ship
    # message). A player who ignored their last two ship messages (Fatigue.ship_backed_off?) gets one ship message a cycle: the highest step due, never the heads-up.
    # A ship step is never sent while the player is on the site (Decider, :on_site). Four messages a cycle at most, and at most one a local day, except that the last call may still follow that day's heads-up (two a day at most); the cost step
    # never goes twice on one day. "I'll ship later" snoozes that step for 2 hours and brings it
    # back once; "Stop reminding me" ends the cycle's messages. A tired player (three ignored critical messages and two late ships) gets one message, the last call.
    # The pre-quiet catch (21:45) sends step one early to a night coder who will probably pass the line tonight.
    module ShipLadder
      KEYS = { 1 => "ship_reminder_dm", 2 => "ship_last_call", 3 => "ship_costing" }.freeze
      STOP = "stop_cycle".freeze
      LATER = "later".freeze

      module_function

      def candidate(state)
        return nil unless state.project && state.can_ship?

        quiet_catch = false
        step = due_step(state)
        if step.nil? && pre_quiet_catch?(state)
          step = 1
          quiet_catch = true
        end
        return nil unless step

        key = message_key(step)
        return nil unless key

        prefix = cycle_prefix(state)
        subject = "#{prefix}:s#{step}"
        snoozed = nil
        returning = false
        if offered?(state.user, key, subject)
          snoozed = snooze_return(state, step)
          returning = snoozed.nil? && return_due?(state, key, subject)
          return nil unless snoozed || returning

          subject = snoozed ? "#{prefix}:z#{snoozed.id}" : "#{prefix}:r#{state.session_start.to_i}"
          return nil if offered?(state.user, key, subject)
        end

        build(state, step, key, subject, returning: returning || snoozed.present?, quiet_catch: quiet_catch)
      end

      # The return trigger: a new session began after an away gap, this step's message went out before that session (not the one that triggered it), and the
      # cycle has not used its return yet.
      def return_due?(state, key, subject)
        return false unless state.new_session? && state.ship_due?
        return false if live_card(state) # the card is edited in place instead (Living.refresh)

        sends = cycle_sends(state)
        return false if sends.count { |send| send.subject_key.split(":")[3].to_s.start_with?("r") } >= state.config.ship_returns_per_cycle

        previous = DmSend.counted.where(user_id: state.user.id, subject_key: subject, dm_message_id: DmMessage.where(key: key).select(:id)).maximum(Arel.sql(DmSend::STAMP))
        previous.nil? || previous < state.session_start
      end

      # The cycle's ship card that still has live buttons, or nil.
      def live_card(state)
        Living.live_cards(state.user, now: state.now, config: state.config).find do |card|
          KEYS.value?(card.dm_message.key) && card.subject_key.start_with?("#{cycle_prefix(state)}:")
        end
      end

      # The step due now (1 to 3), or nil.
      def due_step(state)
        return nil unless state.ship_due? # the dashboard's own ship decision: the clock has reached 4h 30m (never the daily goal)

        clock = state.ship_clock
        return 3 if clock > state.line
        return 2 if clock >= last_call_at(state) && clock <= state.line
        return 1 if clock >= state.config.heads_up_seconds && clock < state.line

        nil
      end

      # The clock reading at which the last call goes out for this player.
      def last_call_at(state)
        config = state.config
        typical = state.typical_session_seconds.clamp(config.last_call_min.to_i, config.last_call_max.to_i)
        [ [ state.line - typical, config.heads_up_seconds + config.last_call_after_heads_up.to_i ].max, state.line - 5.minutes.to_i ].min
      end

      # The pre-quiet catch: it is the last slot before quiet hours, the player has history, usually codes late at night and the typical session would take them
      # past the line tonight.
      def pre_quiet_catch?(state)
        return false unless Quiet.pre_quiet?(state.now, state.zone, config: state.config)
        return false unless state.ship_clock < state.line && state.sessions.size >= state.config.pre_quiet_min_sessions
        return false unless state.ship_clock + state.typical_session_seconds > state.line

        late = state.sessions.last(5).count { |session| night?(session[:start].in_time_zone(state.zone).hour) || night?(session[:finish].in_time_zone(state.zone).hour) }
        late >= 3
      end

      def night?(hour) = hour >= 22 || hour < 3
      private_class_method :night?

      def cycle_prefix(state) = "ship:#{state.project.id}:#{state.last_ship_id}"

      # The message that carries a step: its own, else step one's (a step whose message is off is still sent, in step one's words).
      def message_key(step)
        [ KEYS[step], KEYS[1] ].find { |key| DmMessage.exists?(key: key, enabled: true) }
      end

      def offered?(user, key, subject) = DmSend.where(user_id: user.id, subject_key: subject, dm_message_id: DmMessage.where(key: key).select(:id)).exists?

      # DmSends this cycle (any step's message), for the cap and the snooze rules.
      def cycle_sends(state)
        ids = DmMessage.where(key: KEYS.values).select(:id)
        DmSend.counted.where(user_id: state.user.id, dm_message_id: ids).where("subject_key LIKE ?", "#{cycle_prefix(state)}:%").order(:id).to_a
      end

      # Why a due candidate must not go (a Symbol), or nil.
      def block_reason(state, candidate)
        sends = cycle_sends(state)
        return :cycle_stopped if sends.any? { |send| send.action == STOP }
        return :cycle_cap if sends.size >= state.config.ship_cycle_cap
        return :ship_day_cap if day_blocked?(state, candidate)
        return :critical_tired if tired?(state) && candidate.step != 2
        return :ship_backoff if Fatigue.ship_backed_off?(state.user, now: state.now, config: state.config) && (candidate.step == 1 || sends.any?)

        nil
      end

      # One ship message a local day, except the last call after that day's heads-up; the cost step never twice on one day (any ship message of the cycle's
      # project counts: the day is the player's local day).
      def day_blocked?(state, candidate)
        window = DailyCap.day(state.user, state.now)
        ids = DmMessage.where(key: KEYS.values).select(:id)
        today = DmSend.counted.where(user_id: state.user.id, dm_message_id: ids, host_send_id: nil).where("#{DmSend::STAMP} >= ? AND #{DmSend::STAMP} < ?", window.begin, window.end).to_a
        return false if today.empty? || candidate.subject_key.include?(":z") # a snooze the player asked for is theirs to have back
        return true if candidate.step == 3 && today.any? { |send| step_of(send) == 3 }
        return true if today.size >= state.config.ship_per_day

        !(candidate.step == 2 && today.all? { |send| step_of(send) == 1 })
      end

      # A step the player snoozed ("I'll ship later") that is due to come back: it waits `snooze` and returns once, inside the next 45 minutes (a return that
      # falls in quiet hours lapses: nothing is replayed). The return itself, snoozed again, ends it. The cost step is never snoozed.
      def snooze_return(state, step)
        return nil if step == 3

        sends = cycle_sends(state)
        sends.find do |send|
          send.action == LATER && step_of(send) == step && send.subject_key.end_with?(":s#{step}") && send.acted_at &&
            state.now.between?(send.acted_at + state.config.snooze, send.acted_at + state.config.snooze + 45.minutes) &&
            sends.none? { |other| other.subject_key.end_with?(":z#{send.id}") }
        end
      end

      def step_of(send) = send.vars["step"].to_i

      def tired?(state)
        config = state.config
        return false unless Fatigue.critical_ignored(state.user, config.critical_tired_ignored, now: state.now, config: config)

        late = Ship.window_taken.where(user_id: state.user.id).order(id: :desc).limit(5).count { |ship| ship.coded_seconds > state.line }
        late >= config.critical_tired_late_ships
      end

      def build(state, step, key, subject, returning:, quiet_catch:)
        extras = { "step" => step, "buttons" => (commit_with?(state) ? [ "commit_link" ] : []) + [ step == 3 ? STOP : LATER ] }
        extras["lead"] = "You'll probably pass #{hours_label(state.line)} tonight, so ship first to keep the full rate." if quiet_catch
        Candidate.build(key: key, lane: "critical", need: :ship, subject_key: subject, vars: vars(state, step), buttons_vars: Dms::CommitShipReminder.links(state.project),
                        step: step, extras: extras, bump: returning || step > 1, meta: { "step" => step, "return" => returning, "pre_quiet" => quiet_catch })
      end
      private_class_method :build

      # The commit button joins a ship message when 30 or more minutes are uncommitted and GitHub is not finding the player's commits.
      def commit_with?(state)
        next_step = state.next_step
        next_step.commit_known && next_step.uncommitted_seconds >= state.config.commit_with_ship_seconds && !state.commit_tracked?
      end

      def vars(state, step)
        project = state.project
        clock = state.ship_clock
        left = [ state.line - clock, 0 ].max
        Dms::CommitShipReminder.vars(state.user, project, state.next_step).merge(
          step: step, ready_text: short_time(clock), left_text: duration_phrase(left), coins_text: (clock / 3600.0 * state.coins_per_hour).round.to_s,
          line_text: hours_label(state.line), full_rate: state.coins_per_hour.to_s,
          floor_rate: (state.coins_per_hour * state.game.deflation_multiplier_milli / 1000.0).round.to_s,
          commit_note: commit_with?(state) ? " Commit your latest work first." : "", line_passed: clock > state.line, date: state.today.iso8601
        ).tap { |hash| hash[:window_text] = Dashboard::Duration.human(clock) }
      end
      private_class_method :vars

      # The numbers a live ship card is refreshed with (Living.refresh).
      def refresh_vars(state, step) = vars(state, step)

      # "4h 36m", "30m".
      def short_time(seconds)
        hours, rest = seconds.divmod(3600)
        minutes = rest / 60
        hours.positive? ? "#{hours}h #{format('%02d', minutes)}m" : "#{minutes}m"
      end

      def duration_phrase(seconds)
        minutes = (seconds / 60.0).ceil
        minutes >= 60 ? short_time(minutes * 60).sub(/ 00m\z/, "") : "#{[ minutes, 1 ].max} minutes"
      end

      def hours_label(seconds)
        hours = seconds / 3600.0
        "#{hours == hours.to_i ? hours.to_i : hours.round(1)}h"
      end
    end
  end
end
