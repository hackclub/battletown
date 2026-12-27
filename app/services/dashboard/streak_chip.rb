module Dashboard
  # The streak chip on the redesigned stage ("×1.07", "4 days · next ×1.08"): it opens the streak pop-up. Everything is read from what the presenter already holds (the
  # streak picture and the bonus ramp), so it costs no query of its own.
  #
  #   * `multiplier_text` is today's multiplier (Presenter#streak_multiplier, written the mockup's way, "×1.07"); nil with no streak running.
  #   * `days` / `days_text` are the streak days counted so far (today once it has reached its mark).
  #   * `next_multiplier_text` is the multiplier of the day after today, from the same ramp (and the welcome-back floor); nil when it earns nothing.
  #   * `note` is the small line under the multiplier: the day count and the next multiplier, or the card's own headline with no streak running.
  #   * `state` is the streak card's: :empty, :active, :broken or :frozen.
  StreakChip = Data.define(:state, :multiplier_text, :days, :days_text, :next_multiplier_text, :note) do
    def self.for(presenter)
      snap = presenter.streak_snapshot
      card = presenter.quick_streak
      multiplier = presenter.streak_multiplier
      multiplier_text = multiplier && "×#{multiplier.delete_suffix('×')}"
      next_bps = presenter.projected_streak_bps(snap.carried_quick + 2, presenter.today_date + 1)
      next_text = (next_multiplier_text(next_bps) if multiplier_text && next_bps.positive?)
      days_text = Presenter.days_text(snap.quick_days)
      note = multiplier_text ? [ days_text, ("next #{next_text}" if next_text) ].compact.join(" · ") : card.headline
      new(state: card.state, multiplier_text: multiplier_text, days: snap.quick_days, days_text: days_text, next_multiplier_text: next_text, note: note)
    end

    def self.next_multiplier_text(bps) = format("×%.2f", Rational(10_000 + bps, 10_000).round(2))
    private_class_method :next_multiplier_text
  end
end
