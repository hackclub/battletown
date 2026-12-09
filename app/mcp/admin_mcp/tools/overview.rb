module AdminMcp::Tools::Overview
  # The top of /admin: what is waiting on staff, live (AdminWaiting).
  class AdminSummary < AdminMcp::Tool
    reads "admin_summary", "What is waiting",
          "What the top of the admin dashboard shows, live: ships waiting for review (and how many are on flagged projects) and when the oldest was sent, " \
          "flagged projects, orders requested and on hold, merch claims, and system problems (the Unified YSWS push, picture deletions, the survey sync). " \
          "A null count means that part is switched off. Also ships by status. Numbers only; metrics has the dashboard's sections."

    def self.run(_args, _caller)
      waiting = AdminWaiting.call
      { waiting: waiting.to_h.merge(total: waiting.total, systems: waiting.systems), ships_by_status: Ship.where.not(status: "draft").group(:status).count }
    end
  end

  # The dashboard's sections of numbers (AdminCache, the same cached values the page shows).
  class Metrics < AdminMcp::Tool
    SECTIONS = %w[people pipeline program].freeze

    reads "metrics", "Dashboard numbers",
          "One section of the admin dashboard's numbers, from the same cache the page reads (up to 5 minutes old; computed_at says when): people (sign-ups, " \
          "who is coding, day-one and retention, splits by verification, referral, prize and kind), pipeline (the onboarding funnel for a sign-up week, and " \
          "who is stuck on each step: display names and user ids, as the dashboard lists them), or program (ships and decisions per day, review time, approved " \
          "hours and pace, the shop, NPS, the boss). Staff, simulated players and testers are left out, as on the page.",
          { section: { type: "string", enum: SECTIONS, description: "Which section." },
            week: { type: "string", description: "pipeline only: the sign-up week, as a date in it (YYYY-MM-DD). Default the latest." } },
          required: %w[section]

    def self.run(args, _caller)
      section = args[:section].presence_in(SECTIONS) or raise AdminMcp::Refused, "section is people, pipeline or program."
      today = AdminClock.today
      week = (OnboardingFunnel.week_for(text(args[:week], max: 10).presence, today: today)&.starts_on&.iso8601 if section == "pipeline")
      entry = AdminCache.fetch(:"overview_#{section}", today: today.iso8601, week: week)
      { section: section, computed_at: entry.computed_at, data: deep_hash(entry.value) }
    end

    # Data objects all the way down, as plain hashes.
    def self.deep_hash(value)
      case value
      when Data then value.to_h.transform_values { deep_hash(it) }
      when Hash then value.transform_values { deep_hash(it) }
      when Array then value.map { deep_hash(it) }
      else value
      end
    end
  end
end
