module Shop
  # When the free signup sticker is shown and can be claimed: once a player has coded `stickers.unlock_minutes` (config/game.yml, 15) in total
  # on the platform. The total is the game's own counted coding time since sign-up (Hours::Totals: the same counting as streaks and boss damage,
  # days before sign-up left out, each day net of adjustments and never below zero), all days added up, not one day.
  #
  #   unlock = Shop::StickerUnlock.new(user)
  #   unlock.state        # :none (no sticker on offer), :claimed, :locked or :unlocked
  #   unlock.minutes_done # 7 (whole minutes, never above the target)
  #   unlock.require_unlocked! # raises Shop::StickerLocked ("Code for 15 minutes to unlock your free sticker. 8 minutes to go.")
  #
  # The dashboard pop-up, the progress bar, GET /shop/sticker and Shop::ClaimSticker all ask this one class, so they can never disagree.
  class StickerUnlock
    # `unlock_seconds` is `unlock_minutes` in seconds. Read through `Config.current`; tests build a variant with `Config.current.with(...)`.
    Config = Data.define(:unlock_minutes) do
      def self.current
        @current ||= from_hash(Rails.application.config_for(:game).fetch(:stickers))
      end

      def self.reset!
        @current = nil
      end

      def self.from_hash(raw)
        minutes = Integer(raw.fetch(:unlock_minutes).to_s, 10, exception: false)
        raise ArgumentError, "game.yml: stickers.unlock_minutes must be a whole number from 1 to 1440" unless minutes&.between?(1, 1440)

        new(unlock_minutes: minutes)
      end

      def unlock_seconds = unlock_minutes * 60
    end

    EARLIEST_DATE = Date.new(2000, 1, 1)

    attr_reader :user, :config

    def initialize(user, config: Config.current)
      @user = user
      @config = config
    end

    # :none (staff archived the sticker, so there is nothing to offer), :claimed, :locked (coded less than the target) or :unlocked.
    def state
      return :none unless Prize.free_signup
      return :claimed if claimed?

      unlocked? ? :unlocked : :locked
    end

    def claimed? = Order.exists?(user_id: user.id, kind: "signup_sticker")

    def unlocked? = coded_seconds >= config.unlock_seconds

    # All counted coded seconds since sign-up (each day net of adjustments, floored at zero, days before the first counted date left out).
    def coded_seconds
      @coded_seconds ||= Hours::Totals.seconds_by_date(user, EARLIEST_DATE..).values.sum
    end

    def unlock_minutes = config.unlock_minutes

    # Whole minutes coded so far, never above the target (what the bar shows: "7 of 15 min").
    def minutes_done = [ coded_seconds / 60, config.unlock_minutes ].min

    # Whole minutes still to code, rounded up so 14 minutes 1 second is "1 minute to go" and never "0 minutes to go" while locked.
    def minutes_left = [ ((config.unlock_seconds - coded_seconds) / 60.0).ceil, 0 ].max

    def message
      "Code for #{config.unlock_minutes} minutes to unlock your free sticker. #{minutes_left} #{"minute".pluralize(minutes_left)} to go."
    end

    def require_unlocked!
      raise StickerLocked.new(message) unless unlocked?
    end

    # What the live stage sends the page (BossFightersController): nil when there is nothing to show.
    def live_payload
      current = state
      return unless %i[locked unlocked].include?(current)

      { unlocked: current == :unlocked, minutes: minutes_done, target: config.unlock_minutes, text: progress_text, label: progress_words }
    end

    # "7 of 15 min" (what is written beside the bar) and "7 of 15 minutes" (what a screen reader hears).
    def progress_text = "#{minutes_done} of #{config.unlock_minutes} min"

    def progress_words = "#{minutes_done} of #{config.unlock_minutes} minutes"
  end
end
