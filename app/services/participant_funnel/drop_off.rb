class ParticipantFunnel
  # The step-by-step onboarding drop-off (/admin/analytics, "Onboarding drop-off"): for each screen of Onboarding::Flow, in flow order, how many
  # reached it, how many got past it and where the rest went. Read from insights.events only (staff, simulated players and listed testers are not in
  # the view), aggregates only: no id, name or email leaves it.
  #
  # THE UNIT. An event belongs to the person when it has one (people.person_id: the visit was stamped with the account at sign-up, so the steps they
  # took BEFORE signing up count for the person too) and otherwise to the anonymous browser visit. So one journey is one continuous distinct count,
  # and a person who signed up is never counted twice. What stays double counted: a person who never signs up and uses two devices (two visits),
  # and one who came back after 30 idle minutes before signing up (the old visit was never stamped with the account).
  #
  # THE COHORT. A unit is in a period when its FIRST journey event (a step viewed or completed, not a teen, signed up) falls in it, and it is followed
  # to the end whenever its later events happen, like Visits. Like every funnel the page shows, a count of one to four is "<5" when the result is a
  # part of the population (a period); all time is never hidden.
  #
  # VIEWED / COMPLETED. "Viewed" is the unit fired onboarding_step_viewed for the step OR completed it (a completed step was seen, even if its view
  # event was lost), so completed is never above viewed and a rate never passes 100%. Each step's rates use its own viewers, so a step only some people
  # see (CONDITIONAL) has the right denominator without knowing their answers. "Completed" is onboarding_step_completed for the step, except for the
  # four screens that fire no such event (COMPLETED_BY).
  module DropOff
    # Steps that fire no onboarding_step_completed of their own, and the event that marks getting past them:
    #   signup     the button goes to Hack Club sign-in, so getting past it is a new account (signed_up)
    #   account    a Hackatime link made during onboarding (hackatime_linked from onboarding); when it already works the screen is skipped with no
    #              event, and that link is still the mark
    #   celebrate  the finish (onboarding_completed)
    COMPLETED_BY = {
      "signup" => "name = 'signed_up'",
      "account" => "name = 'hackatime_linked' AND source = 'onboarding'",
      "celebrate" => "name = 'onboarding_completed'"
    }.freeze
    # Steps only some people are shown: their "change from the step before" is not worked out (the step before is not what they were sent from).
    CONDITIONAL = {
      "support" => "Only people who said they have made little or nothing before.",
      "stops" => "Not shown to people who have never made a project.",
      "stops_answer" => "Only after a choice on the step before that has an answer to show.",
      "found" => "Skipped (no screen, no event) when a referral link already told us.",
      "crew" => "Only while the team flag is on, and skippable: the person starts a team, joins one, or goes on. Not shown to someone already in a team."
    }.freeze
    ABOUT = {
      "age" => "Not-a-teen answers end here (see the exit row below); everyone else carries on.",
      "signup" => "Getting past it is creating the account (Hack Club sign-in). Before this line a count is a browser visit, or the person it became.",
      "account" => "Reached = saw the screen or linked Hackatime on the way. Done = a Hackatime link made during onboarding.",
      "celebrate" => "Done = onboarding finished (onboarding_completed)."
    }.freeze
    LABELS = {
      "age" => "Age", "prize" => "Prize", "made" => "Made something before", "support" => "Reassurance for new coders", "coding_when" => "When they code",
      "schedule" => "Schedule and pace", "stops" => "What stops them", "stops_answer" => "Answer to what stops them", "signup" => "Sign-up (pledge)",
      "account" => "Hackatime", "found" => "How they found us", "crew" => "Team (optional)", "celebrate" => "Celebrate"
    }.freeze
    BEFORE = "before_signup".freeze
    AFTER = "after_signup".freeze
    SUMMARY = "finished".freeze
    PLAYERS = "player_funnel".freeze
    EVENTS = %w[onboarding_step_viewed onboarding_step_completed onboarding_ineligible signed_up hackatime_linked onboarding_completed].freeze
    ANCHORS = %w[onboarding_step_viewed onboarding_step_completed onboarding_ineligible signed_up].freeze
    BADGES = %w[drop_1 drop_2 drop_3].freeze
    # The tail, read from the participant funnel (people who signed up in the period: the numbers of the Participant funnel report).
    PLAYER_STEPS = %i[onboarded linked_hackatime first_active_day].freeze

    class << self
      # { rows: [...], first_event_at: Time or nil, units: n, filtered: bool }. Every row has every column key (blank = nil); a divider has `divider: true`.
      def run(since: nil, until: nil)
        upto = binding.local_variable_get(:until)
        filtered = !(since.nil? && upto.nil?)
        counts = counts(since, upto)
        players = ParticipantFunnel.run(since: since, until: upto)
        { rows: rows(counts, players, filtered), first_event_at: first_event_at, units: counts.fetch("units"), filtered: filtered }
      end

      def keys = ::Onboarding::Flow::KEYS

      private

      def connection = ParticipantFunnel.connection

      def first_event_at
        connection.select_value("SELECT MIN(occurred_at) FROM insights.events WHERE name IN ('onboarding_step_viewed', 'onboarding_step_completed')")&.to_time&.utc
      end

      def counts(since, upto)
        row = connection.select_one(query(since, upto), "ParticipantFunnel::DropOff") || {}
        row.transform_values(&:to_i)
      end

      def completed_condition(key) = COMPLETED_BY.fetch(key) { "name = 'onboarding_step_completed' AND step = #{connection.quote(key)}" }

      def query(since, upto)
        lower, upper = ParticipantFunnel.bounds(since, upto)
        clauses = [ "first_at IS NOT NULL" ]
        binds = {}
        (clauses << "first_at >= :lower"; binds[:lower] = lower) if lower
        (clauses << "first_at < :upper"; binds[:upper] = upper) if upper
        per_step = keys.flat_map do |key|
          done = "(#{completed_condition(key)})"
          [ "bool_or(#{done}) AS done_#{key}", "bool_or(#{done} OR (name = 'onboarding_step_viewed' AND step = #{connection.quote(key)})) AS seen_#{key}" ]
        end
        counted = keys.flat_map { |key| [ "COUNT(*) FILTER (WHERE seen_#{key}) AS seen_#{key}", "COUNT(*) FILTER (WHERE done_#{key}) AS done_#{key}" ] }
        sql = <<~SQL.squish
          SELECT COUNT(*) AS units, #{counted.join(', ')},
                 COUNT(*) FILTER (WHERE ineligible) AS ineligible, COUNT(*) FILTER (WHERE finished) AS finished
          FROM (
            SELECT MIN(occurred_at) FILTER (WHERE name IN (#{ANCHORS.map { |name| connection.quote(name) }.join(', ')})) AS first_at,
                   #{per_step.join(', ')},
                   bool_or(name = 'onboarding_ineligible') AS ineligible, bool_or(name = 'onboarding_completed') AS finished
            FROM (
              SELECT CASE WHEN person_id IS NOT NULL THEN 'p' || person_id::text ELSE 'v' || visit_id::text END AS unit,
                     name, props->>'step' AS step, props->>'from' AS source, occurred_at
              FROM insights.events
              WHERE name IN (#{EVENTS.map { |name| connection.quote(name) }.join(', ')}) AND (person_id IS NOT NULL OR visit_id IS NOT NULL)
            ) events
            GROUP BY unit
          ) per_unit
          WHERE #{clauses.join(' AND ')}
        SQL
        ParticipantFunnel.sanitize([ sql, binds ])
      end

      # ---- rows -------------------------------------------------------------------------------------------------------------------------

      def rows(counts, players, filtered)
        first = counts.fetch("seen_#{keys.first}")
        worst = worst_steps(counts)
        out = []
        previous = nil # the viewers of the last step everyone is shown
        out << divider(BEFORE, "Before sign-up: each count is one browser visit (or the person it became), so a person on two devices can count twice")
        signup_index = keys.index("signup")
        keys.each_with_index do |key, index|
          block = index <= signup_index ? BEFORE : AFTER
          if index == signup_index + 1
            out << divider(AFTER, "After sign-up: each count is one person (an account exists). The steps above them were taken by the same people as visits.")
          end
          out << step_row(key, block, counts, first, filtered, (previous unless CONDITIONAL.key?(key)), worst.index(key))
          previous = counts.fetch("seen_#{key}") unless CONDITIONAL.key?(key)
          out << exit_row(counts, filtered) if key == "age"
        end
        out << divider(SUMMARY, "Finished")
        out << finished_row(counts, first, filtered)
        out.concat(player_rows(players, filtered))
        out
      end

      def blank_row = { block: nil, key: nil, step: nil, viewed: nil, completed: nil, completed_percent: nil, dropped: nil, dropped_percent: nil,
                        retention_percent: nil, change_percent: nil, flag: nil, about: nil }

      def divider(block, text) = blank_row.merge(block: block, key: "divider", step: text, divider: true)

      def hide(count, filtered) = filtered && count.between?(1, MIN_CELL - 1) ? SUPPRESSED : count

      def percent(part, whole) = whole.positive? ? (part * 100.0 / whole).round(1) : nil

      def step_row(key, block, counts, first, filtered, previous, rank)
        seen = counts.fetch("seen_#{key}")
        done = counts.fetch("done_#{key}")
        lost = [ seen - done, 0 ].max
        shown = [ hide(seen, filtered), hide(done, filtered), hide(lost, filtered) ]
        visible = shown.none?(SUPPRESSED) # a hidden count hides the rates that would give it away
        blank_row.merge(
          block: block, key: key, step: label(key), viewed: shown[0], completed: shown[1], dropped: shown[2],
          completed_percent: (percent(done, seen) if visible), dropped_percent: (percent(lost, seen) if visible),
          retention_percent: (percent(seen, first) if shown[0] != SUPPRESSED && hide(first, filtered) != SUPPRESSED),
          change_percent: (change(seen, previous) if previous && shown[0] != SUPPRESSED && hide(previous, filtered) != SUPPRESSED),
          flag: (BADGES[rank] if rank), about: CONDITIONAL[key] || ABOUT[key]
        )
      end

      def change(seen, previous) = previous.positive? ? ((seen - previous) * 100.0 / previous).round(1) : nil

      def label(key) = LABELS.fetch(key) { key.humanize }

      # People who told us they are not a teen: an exit from the age step (they are part of its drop-off, not on top of it).
      def exit_row(counts, filtered)
        count = counts.fetch("ineligible")
        seen = counts.fetch("seen_age")
        shown = hide(count, filtered)
        blank_row.merge(block: BEFORE, key: "ineligible", step: "Exit: told us they are not a teen", dropped: shown,
                        dropped_percent: (percent(count, seen) if shown != SUPPRESSED && hide(seen, filtered) != SUPPRESSED),
                        about: "Part of the drop-off at the age step above, not extra people.")
      end

      def finished_row(counts, first, filtered)
        done = counts.fetch("finished")
        shown = hide(done, filtered)
        blank_row.merge(block: SUMMARY, key: "finished", step: "Finished onboarding", completed: shown,
                        retention_percent: (percent(done, first) if shown != SUPPRESSED && hide(first, filtered) != SUPPRESSED),
                        about: "Of everyone who reached the first step (in the same period, from the events).")
      end

      # The three flow steps that lost the most people (viewed but not completed); a step losing under MIN_CELL is not a headline.
      def worst_steps(counts)
        losses = keys.filter_map do |key|
          lost = counts.fetch("seen_#{key}") - counts.fetch("done_#{key}")
          [ key, lost ] if lost >= MIN_CELL
        end
        losses.sort_by { |key, lost| [ -lost, keys.index(key) ] }.first(BADGES.size).map(&:first)
      end

      # From ParticipantFunnel.run for the same period, the same definitions as the Participant funnel report: not recomputed.
      def player_rows(players, filtered)
        total = players.fetch(:total)
        ever = players.fetch(:ever_reached).index_by { |step| step[:key] }
        rows = [ divider(PLAYERS, "Player funnel: people who SIGNED UP in the period, from the product tables (a different group from the rows above, so not a % of them)") ]
        PLAYER_STEPS.each do |key|
          step = ever.fetch(key)
          count = step.fetch(:count)
          rows << blank_row.merge(block: PLAYERS, key: key.to_s, step: ParticipantFunnel::STEPS.find { |candidate| candidate.key == key }.label, completed: count,
                                  about: (count.is_a?(Integer) && total.positive? ? "#{percent(count, total)}% of the #{ActiveSupport::NumberHelper.number_to_delimited(total)} people who signed up." : nil))
        end
        rows
      end
    end
  end
end
