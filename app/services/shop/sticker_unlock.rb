module Shop
  # When the free signup sticker is earned: after the player's first `sticker.unlock_minutes` (config/game.yml, 15) of coded time counted in
  # Battletown. That is the hours ledger (Hours::Totals), the same coded time the dashboard, streaks and coins read; Hackatime syncs into it.
  module StickerUnlock
    module_function

    def unlock_seconds = @unlock_seconds ||= Integer(Rails.application.config_for(:game).fetch(:sticker).fetch(:unlock_minutes)) * 60

    def earned?(user) = remaining_seconds(user).zero?

    def remaining_seconds(user) = [ unlock_seconds - Hours::Totals.total_seconds(user), 0 ].max

    # Whole minutes left, rounded up, for the goal line ("Code 6 more minutes").
    def remaining_minutes(user) = (remaining_seconds(user) / 60.0).ceil
  end
end
