module Admin
  # What the NEXT boss gets (PATCH /admin/bosses/settings, the "Next boss" form on the chain page): its health in HP and its base rate in
  # HP per shipped hour. The boss that is live keeps the health and rate it spawned with; a change reaches the next spawn only, which reads
  # the row without locking it, so saving here never delays a defeat.
  #
  # The rate is typed as a decimal ("10", "13.5", up to three places) and stored in thousandths, exactly (no float is involved). Anything else
  # (zero, negative, absurd, not a number) is refused with a plain message and nothing is saved. Two admins saving at once are caught by
  # `lock_version`. The change is recorded in the staff audit trail with the new numbers, in the same transaction.
  class BossSettingsController < BaseController
    RATE_FORMAT = /\A\d{1,4}(?:\.\d{1,3})?\z/
    HP_FORMAT = /\A\d{1,6}\z/

    def update
      fields = params.expect(boss_setting: %i[next_hp next_hp_per_hour lock_version])
      raise ActiveRecord::StaleObjectError.new(settings, "update") if fields[:lock_version].blank?

      hp, rate = readings(fields)
      problems = problems_with(hp, rate)
      return back(alert: problems.join(" "), typed: fields) if problems.any?

      settings.assign_attributes(lock_version: fields[:lock_version], next_hp: hp, next_hp_per_hour_milli: rate)
      changed = BossSetting.transaction do
        settings.save!
        keys = settings.saved_changes.keys & %w[next_hp next_hp_per_hour_milli]
        audit(changed: keys.join(" "), next_hp: hp, next_hp_per_hour_milli: rate) if keys.any?
        keys
      end
      back(notice: changed.any? ? "Saved. The next boss will have #{hp} HP and take #{BossSetting.format_rate(rate)} HP off for every hour shipped. The live boss is not changed." : "Nothing to change.")
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError # an absurd lock_version cannot match the row either
      back(alert: "Someone else changed these settings while you were editing. The form now shows their version: make your change again.")
    end

    private

    def settings = @settings ||= BossSetting.current

    # The health as a whole number and the rate in thousandths, each nil when it is not a plain number of the right shape.
    def readings(fields)
      hp_text = fields[:next_hp].to_s.strip
      rate_text = fields[:next_hp_per_hour].to_s.strip
      [ (hp_text.to_i if hp_text.match?(HP_FORMAT)), (rate_milli(rate_text) if rate_text.match?(RATE_FORMAT)) ]
    end

    def rate_milli(text) = (BigDecimal(text) * 1000).to_i

    def problems_with(hp, rate)
      problems = []
      problems << "Health must be a whole number of HP from #{Boss::HP_RANGE.min} to #{ActiveSupport::NumberHelper.number_to_delimited(Boss::HP_RANGE.max)}." unless hp && Boss::HP_RANGE.cover?(hp)
      unless rate && Boss::HP_PER_HOUR_MILLI_RANGE.cover?(rate)
        low = BossSetting.format_rate(Boss::HP_PER_HOUR_MILLI_RANGE.min)
        high = BossSetting.format_rate(Boss::HP_PER_HOUR_MILLI_RANGE.max)
        problems << "HP per hour must be a number from #{low} to #{high}, with at most three decimals."
      end
      problems << "Nothing was saved." if problems.any?
      problems
    end

    # With `typed` (a refused form) the two numbers ride in the flash, cut short so they fit the cookie, and the chain page puts them back in the boxes.
    def back(typed: nil, **messages)
      flash[:typed_boss_setting] = { "next_hp" => typed[:next_hp].to_s.first(12), "next_hp_per_hour" => typed[:next_hp_per_hour].to_s.first(12) } if typed
      redirect_to(admin_bosses_path(anchor: "next-boss"), status: :see_other, **messages)
    end

    def audit(metadata) = AdminAudit.record!(actor: current_user, action: "boss_settings_updated", subject: settings, metadata: metadata)
  end
end
