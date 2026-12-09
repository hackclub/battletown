module Dms
  module Pacing
    # The decider: for one player, from the state right now, at most ONE message. Runs after each Hackatime sync (Dms::AfterSync) and on the 15-minute tick
    # (Dms::Pacing::Tick). Nothing is queued for later: a message held back is not lost, because the state that justified it is still true at the next run.
    #
    # What a run does:
    #   1. reconcile the live card: a card whose need was met becomes a one-line result, the commit card is edited when it has grown (no buzz);
    #   2. gather the candidates (Candidates) and drop the ones the player's level, quiet hours or their session rule out, each with a reason;
    #   3. merge: ship plus commit is one "Commit, then ship" message, ship plus streak-saver one message (ship first); a delight rides as the first line;
    #   4. rank (ship steps, streak saver, then helpful, then delight) and give the first one that passes the spacing and budget rules the turn:
    #        critical: no daily budget; at least 45 minutes after the last DM unless it replaces a live card
    #        comfort / delight: at least 3 hours after any DM but the intro, a budget of 2 a local day (3 a week at the Quiet level), a delight only with what helpful left
    #   5. offer it through the engine (A/B, holdout and variants as before) and write one DmDecision: candidates, winner, every suppressed one with its reason,
    #      and the numbers used. "Swallowed critical" counts a critical need that went unsent for a reason outside the allowed list (quiet hours, level, snooze ...).
    #
    # Everything stays behind each message's own switch, and the dispatcher's NOTIFICATIONS_ENABLED. A player is only ever worked on under a lock: two runs at
    # once do nothing twice.
    class Decider
      Result = Data.define(:send, :decision, :candidates)

      # Reasons a critical candidate may go unsent without it being a bug: it is a deferral or the player's own choice, and the need is still there next run.
      ALLOWED = %i[quiet_hours night_owl level cycle_cap cycle_stopped critical_tired merged outranked gap away session_active intro_pending].freeze

      def self.call(user, now: Time.current, trigger: :sync, enabled: nil)
        new(user, now: now, trigger: trigger).call(enabled: enabled)
      end

      def initialize(user, now:, trigger:)
        @user = user
        @now = now
        @trigger = trigger
        @suppressed = []
      end

      def call(enabled: nil)
        return nil unless @user&.onboarded? && @user.slack_id.present? && !@user.dm_muted_at
        return nil unless enabled.nil? ? Pacing.enabled? : enabled
        return nil if @user.admin?

        Lock.with(@user) { run }
      end

      private

      def run
        @state = State.new(@user, now: @now)
        Living.reconcile(@state)
        request_sync_near_line
        all = Candidates.gather(@state, @trigger)
        return nil if all.empty?

        hold = Quiet.hold(@now, @state.zone, last_activity_at: @state.last_activity_at)
        passed = all.filter_map { |candidate| candidate unless dropped?(candidate, hold) }
        passed = merge(passed)
        winner, fold = choose(passed)
        send = winner ? offer(winner, fold) : nil
        decision = record(all, winner, send)
        Result.new(send: send, decision: decision, candidates: all)
      end

      # A player near the coin line is synced now (at most once a minute: Hackatime::SyncNow), so the last call is not an hour late; the sync runs the decider again.
      def request_sync_near_line
        return unless @trigger == :tick && @state.last_activity_at && @now - @state.last_activity_at <= 90.minutes
        return unless @state.can_ship? && @state.ship_clock >= @state.config.heads_up_seconds

        Hackatime::SyncNow.later(@user)
      end

      def suppress(candidate, reason)
        @suppressed << { "key" => candidate.key, "lane" => candidate.lane, "need" => candidate.need.to_s, "reason" => reason.to_s }
        true
      end

      # The rules that rule a candidate out before the ranking: quiet hours, the player's level and the ship cycle's own limits.
      def dropped?(candidate, hold)
        reason = hold&.reason || level_reason(candidate) || cycle_reason(candidate)
        reason ? suppress(candidate, reason) : false # true when dropped
      end

      def level_reason(candidate)
        case @state.level
        when :critical_only
          ok = candidate.critical? && ((candidate.need == :ship && candidate.step.to_i >= 2) || (candidate.need == :streak && candidate.meta["streak_days"].to_i >= @state.config.streak_freeze_min_days))
          ok ? nil : :level
        when :quiet
          :level if (candidate.comfort? && candidate.bump) || (candidate.delight? && !candidate.meta["quiet_ok"])
        end
      end

      def cycle_reason(candidate)
        candidate.need == :ship ? ShipLadder.block_reason(@state, candidate) : nil
      end

      # --- merging ---

      def merge(list)
        ship = list.find { |candidate| candidate.need == :ship }
        return list unless ship

        extras = ship.extras.dup
        vars = ship.vars.dup
        merged = []
        list.each do |candidate|
          case candidate.need
          when :commit
            suppress(candidate, :merged)
            merged << candidate.key
            extras["buttons"] = (extras["buttons"] | [ "commit_link" ]) if candidate.vars[:uncommitted_text]
          when :streak
            suppress(candidate, :merged)
            merged << candidate.key
            extras["tail"] = Dms::StreakSaver.tail_line(@state)
            vars[:merged_streak_date] = @state.today.iso8601
          end
        end
        merged_ship = ship.with(extras: extras, vars: vars, merged: merged)
        list.reject { |candidate| %i[commit streak].include?(candidate.need) }.map { |candidate| candidate.equal?(ship) ? merged_ship : candidate }
      end

      # --- choosing ---

      def choose(list)
        ranked = list.sort_by { |candidate| rank(candidate) }
        winner = nil
        ranked.each do |candidate|
          if candidate.delight? && ranked.any? { |other| !other.delight? }
            next # rides along on the winner below
          end

          reason = gate(candidate)
          if reason
            suppress(candidate, reason)
          elsif winner
            suppress(candidate, :outranked)
          else
            winner = candidate
          end
        end
        fold = winner && ranked.find { |candidate| candidate.delight? && !candidate.equal?(winner) && !@suppressed.any? { |entry| entry["key"] == candidate.key && entry["reason"] != "outranked" } }
        [ winner, fold ]
      end

      def rank(candidate)
        case candidate.need
        when :ship then [ 0, -candidate.step.to_i ]
        when :streak then [ 1, 0 ]
        when :commit then [ 2, 0 ]
        when :link then [ 3, 0 ]
        when :plugin then [ 4, 0 ]
        else [ 5, candidate.key == Dms::Milestones::FIRST_SESSION || candidate.key == Dms::Milestones::HALFWAY ? 0 : 1 ]
        end
      end

      # The spacing, session and budget rules. nil when the candidate may go now.
      def gate(candidate)
        state = @state
        config = state.config
        return :session_active if state.active? && (candidate.idle_only || candidate.need == :streak)
        return :away if state.away? && (candidate.need == :commit || (candidate.need == :ship && candidate.step.to_i < 3 && !candidate.meta["pre_quiet"]))

        last = state.last_send_at
        if last && @now - last < config.gap
          covers_live = candidate.critical? && live_card?
          return :gap unless covers_live
        end
        return nil if candidate.critical?

        spoken = state.last_spoken_at
        return :comfort_gap if spoken && @now - spoken < config.comfort_gap
        return :budget if budget_spent?
        return :just_started if candidate.comfort? && state.first_activity_today_at && @now - state.first_activity_today_at < config.first_activity
        return :dashboard_attention if candidate.need == :commit && state.visited_within?(config.dashboard_visit)

        nil
      end

      def live_card? = Living.live_cards(@user, now: @now, config: @state.config).any?

      def budget_spent?
        spent = @state.sends.select { |send| %w[comfort delight].include?(send.dm_message.lane) && send.dm_message.key != Dms::Intro::KEY && send.host_send_id.nil? }
        if @state.level == :quiet
          spent.count { |send| (send.sent_at || send.created_at) > @now - 7.days } >= @state.config.quiet_comfort_per_week
        else
          spent.count { |send| (send.sent_at || send.created_at) >= @state.day_start } >= @state.config.comfort_per_day
        end
      end

      # --- offering ---

      def offer(winner, fold)
        plan = fold && Folding.plan(@state, fold)
        vars = offer_vars(winner, plan)
        send = Dms::Engine.offer(user: @user, key: winner.key, subject_key: winner.subject_key, vars: vars, buttons_vars: winner.buttons_vars, now: @now)
        unless send
          suppress(winner, Dms::Intro.pending?(@user) ? :intro_pending : :engine_declined)
          return nil
        end
        Folding.commit(@state, plan, send) if plan && send.status == "queued"
        send
      end

      def offer_vars(winner, plan)
        extras = winner.extras
        lead = [ extras["lead"], plan&.text ].compact_blank.join("\n")
        vars = winner.vars.to_h.merge(Extras::LEAD => lead.presence, Extras::TAIL => extras["tail"], Extras::BUTTONS => extras["buttons"]).compact
        vars[Extras::OFFER] = true if offer_critical_only?
        vars
      end

      # A player at the Quiet level is asked once whether they want only coin and streak alerts, on the next message that goes.
      def offer_critical_only?
        @state.level == :quiet && !DmSend.where(user_id: @user.id).where("vars ->> '#{Extras::OFFER}' IS NOT NULL").exists?
      end

      # --- the record ---

      def record(all, winner, send)
        swallowed = all.any? { |candidate| candidate.critical? && swallowed?(candidate, winner) }
        DmDecision.create!(user: @user, ran_at: @now, trigger: @trigger.to_s, level: @state.level.to_s, winner_key: winner&.key, winner_lane: winner&.lane, send_id: send&.id,
                           candidates: all.map(&:to_log), suppressed: @suppressed, state: @state.to_log, swallowed_critical: swallowed)
      end

      # A critical candidate that was suppressed for a reason outside the allowed list, or the critical winner the engine declined.
      def swallowed?(candidate, winner)
        entries = @suppressed.select { |entry| entry["key"] == candidate.key && entry["need"] == candidate.need.to_s }
        entries.any? { |entry| ALLOWED.exclude?(entry["reason"].to_sym) }
      end
    end
  end
end
