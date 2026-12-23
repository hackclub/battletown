# Development-only JSON endpoints behind the event simulator panel on the dashboard (app/views/dashboard/_simulator.html.erb):
# make simulated players, make them ship, remove them, and read the numbers back. The simulator writes to the dev database, so
# it also refuses unless that database is on this machine (DevSimulator.check_local_database!). Outside development every request
# is a 404 (same as an unknown path), signed-out visitors are sent to sign in, and the writes are CSRF-protected like any other
# POST (the panel sends the page's token). Never reachable in test or production.
module Dev
  class SimulatorController < ApplicationController
    before_action :require_development!
    before_action :require_login

    rescue_from DevSimulator::Refused do |error|
      render json: { error: error.message }, status: :unprocessable_content
    end

    # (Not named `status`: that is the response status on every controller.)
    def numbers
      render json: { status: DevSimulator::Status.call(user: current_user) }
    end

    def create_players
      result = DevSimulator::Players.call(count: params[:count], today: today)
      message = if result.created.zero? && result.credited.zero?
        "Nothing changed: those #{result.existing} players are already there and have coded today. #{result.total} players in all."
      else
        "#{result.created} created, #{result.existing} already there, #{result.credited} coded today. #{result.total} players in all."
      end
      respond_with_status(message, result)
    end

    # "defeat this boss": one ship for exactly what the boss has left, so it falls and the next boss appears at once.
    def defeat
      result = DevSimulator::Defeat.call
      respond_with_status("#{result.boss_name} defeated. #{result.spawned_name} has appeared at full health.", result, hit_hp: hp(result.damage), fell: true)
    end

    def ship
      boss_before = Bosses::Current.live
      result = DevSimulator::Ship.call(mode: params[:mode].to_s, percent: params.fetch(:percent, 30), count: params.fetch(:count, 3), today: today,
                                       hours_min: params.fetch(:hours_min, DevSimulator::DEFAULT_HOURS_MIN), hours_max: params.fetch(:hours_max, DevSimulator::DEFAULT_HOURS_MAX))
      boss_after = Bosses::Current.live
      fell = boss_before.present? && boss_after&.id != boss_before.id
      # `hit_hp` is what the panel floats up from the boss; `fell` stops its auto mode.
      respond_with_status(ship_message(result, boss_after, fell: fell), result, hit_hp: hp(result.damage), fell: fell)
    end

    def reset
      result = DevSimulator::Reset.call(clear_defeat: params[:clear_defeat].to_s == "true")
      message = if result.removed.zero? && result.cleared_defeat.zero? && result.undo_refused.nil?
        "Nothing to remove: there are no simulated players."
      else
        reset_message(result)
      end
      respond_with_status(message, result)
    end

    private

    # The UTC date, not the developer's local one: the hours ledger days (the players' coding day and the ships' windows) are counted on it, so
    # the panel and the page have to name the same day.
    def today = Hours::Days.today("UTC")

    # One answer for every action: a sentence for the panel, the counts of what just ran and the numbers to redraw the page with.
    def respond_with_status(message, result, **extra)
      Bosses::Fighters.forget # the stage's fighters are cached for 20 seconds; the panel (and the page, on boss:refresh) must see this action
      render json: { message: message, status: DevSimulator::Status.call(user: current_user, last: result.to_h.merge(extra)) }
    end

    # HP-seconds as HP with one decimal: what the panel floats up from the boss.
    def hp(hp_seconds) = (hp_seconds / 3600.0).round(1)

    def hp_text(hp_seconds) = hp(hp_seconds).to_s.delete_suffix(".0")

    # Says plainly what a ship did to the boss, and why not when it did nothing. `boss` is the boss that is live now.
    def ship_message(result, boss, fell:)
      return "Nobody shipped#{skipped_words(result.skipped)}. The boss took no damage." if result.shipped.zero?

      words = "#{result.shipped} of #{result.players} shipped#{skipped_words(result.skipped)}. #{hp_text(result.damage)} HP hit the boss."
      fell ? "#{words} The boss is defeated and #{boss&.name || 'the next boss'} has appeared!" : words
    end

    def reset_message(result)
      removed = "Removed #{result.removed} simulated players"
      return "#{removed}. #{result.undo_refused}" if result.undo_refused

      result.cleared_defeat.positive? ? "#{removed} and undid the latest boss defeat." : "#{removed}."
    end

    def skipped_words(skipped)
      return "" if skipped.empty?

      " (skipped #{skipped.map { |reason, count| "#{count} #{reason.to_s.tr('_', ' ')}" }.join(', ')})"
    end

    def require_development!
      raise ActionController::RoutingError, "Not Found" unless Rails.env.development?
    end
  end
end
