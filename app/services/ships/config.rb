require "bigdecimal"

module Ships
  # Tunables from config/game.yml under `ships:`. Read through `Ships::Config.current`; every value is converted
  # once into integer seconds (the hours are decimals in the file, never floats at run time).
  Config = Data.define(:step_seconds, :changes_needed_reasons, :reject_reasons, :reminder_seconds, :project_time_from, :tutorial_own_min_chars,
                     :tutorial_rejection_reason, :double_claim_todo, :double_claim_cutoff_line, :double_claim_returned_line,
                     :double_claim_empty_line, :double_claim_unreproducible_line) do
    def self.current
      @current ||= from_hash(Rails.application.config_for(:game).fetch(:ships))
    end

    def self.reset!
      @current = nil
    end

    # The step approved hours go in for a ship of this much coded time: the configured step, unless that leaves fewer than 10 positions
    # (a 0.27 hour ship in 0.25 hour steps has one), then the largest finer step that does (0.1, 0.05 or 0.01 hours). The slider and Ships::Approve both ask this.
    def step_seconds_for(coded_seconds)
      steps = ([ 36, 180, 360 ].select { |fine| fine < step_seconds } + [ step_seconds ]).sort
      room = coded_seconds.to_i / 10
      steps.reverse.find { |candidate| candidate <= room } || steps.first
    end

    def self.from_hash(raw)
      step = seconds(raw.fetch(:approval_step_hours), "ships.approval_step_hours")
      raise ArgumentError, "game.yml: ships.approval_step_hours must be at least one second" unless step.positive?

      reasons = reason_list(raw, :changes_needed_reasons)
      reject_reasons = reason_list(raw, :reject_reasons)

      # Slack nudges: the first is the ship reminder, the second the MVP nudge (Notifications::ShipReminders).
      reminders = Array(raw.fetch(:reminder_hours)).map { |hours| seconds(hours, "ships.reminder_hours") }
      raise ArgumentError, "game.yml: ships.reminder_hours must be two increasing positive numbers of hours" unless reminders.size == 2 && reminders.all?(&:positive?) && reminders.first < reminders.last

      # The tutorial guard: the shortest explanation of what was made one's own, and the reviewer's one-click reason (one of the quick reasons).
      own_min = raw.fetch(:tutorial_own_min_chars)
      raise ArgumentError, "game.yml: ships.tutorial_own_min_chars must be a whole number from 1 to #{Ship::MADE_IT_OWN_MAX}" unless own_min.is_a?(Integer) && own_min.between?(1, Ship::MADE_IT_OWN_MAX)

      tutorial_reason = raw.fetch(:tutorial_rejection_reason).to_s.squish
      raise ArgumentError, "game.yml: ships.tutorial_rejection_reason must be one of ships.changes_needed_reasons" unless reasons.include?(tutorial_reason)

      new(step_seconds: step, changes_needed_reasons: reasons.freeze, reject_reasons: reject_reasons.freeze, reminder_seconds: reminders.freeze,
          project_time_from: date(raw[:project_time_from], "ships.project_time_from"), tutorial_own_min_chars: own_min,
          tutorial_rejection_reason: tutorial_reason, double_claim_todo: copy(raw, :double_claim_todo, Ship::REASON_MAX),
          double_claim_cutoff_line: copy(raw, :double_claim_cutoff_line, 400), double_claim_returned_line: copy(raw, :double_claim_returned_line, 400),
          double_claim_empty_line: copy(raw, :double_claim_empty_line, 400), double_claim_unreproducible_line: copy(raw, :double_claim_unreproducible_line, 400))
    end

    # A draft text from the file with {placeholders}; blank or too long is a mistake in the file.
    def self.copy(raw, key, max)
      text = raw.fetch(key).to_s.squish
      raise ArgumentError, "game.yml: ships.#{key} must be 1 to #{max} characters" unless text.length.between?(1, max)

      text
    end

    def self.reason_list(raw, key)
      reasons = Array(raw.fetch(key)).map { |reason| reason.to_s.squish }.reject(&:empty?)
      raise ArgumentError, "game.yml: ships.#{key} entries must be at most #{Ship::REASON_MAX} characters" if reasons.any? { |r| r.length > Ship::REASON_MAX }

      reasons
    end

    # The first local date whose Hackatime time counts on a project ("2026-11-23"), or nil for no cutoff.
    def self.date(value, name)
      return if value.blank?

      value.is_a?(Date) ? value : Date.iso8601(value.to_s)
    rescue ArgumentError
      raise ArgumentError, "game.yml: #{name} must be a date like 2026-11-23 or empty"
    end

    def self.seconds(hours, name)
      value = BigDecimal(hours.to_s) * 3600
      raise ArgumentError, "game.yml: #{name} must be a whole number of seconds when converted" unless value.frac.zero? && !value.negative?

      value.to_i
    end
  end
end
