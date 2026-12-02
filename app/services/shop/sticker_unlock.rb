module Shop
  # When the free signup sticker is earned: after the player's first `sticker.unlock_minutes` (config/game.yml, 15) of coded time on their
  # connected projects, counted in Battletown. That is the hours ledger (the same coded time the dashboard, streaks and coins read), limited to
  # entries whose Hackatime project is linked to one of the player's projects (hackatime_links), on counted dates (from the sign-up date and the
  # project time cutoff, as Projects::CodedTime counts). Entries with no Hackatime project (manual credits, adjustments) do not count.
  # Players created before `sticker.unlock_from` were already offered the sticker, so they keep it at once.
  module StickerUnlock
    module_function

    def config = Rails.application.config_for(:game).fetch(:sticker)

    def unlock_seconds = @unlock_seconds ||= Integer(config.fetch(:unlock_minutes)) * 60

    def grandfathered?(user)
      from = config[:unlock_from].presence
      from.present? && user.created_at < Time.zone.parse(from.to_s)
    end

    def earned?(user) = grandfathered?(user) || remaining_seconds(user).zero?

    def remaining_seconds(user) = [ unlock_seconds - coded_seconds(user), 0 ].max


    # Net ledger seconds on linked Hackatime projects, counted dates only, floored at zero.
    def coded_seconds(user, ships_config: Ships::Config.current)
      first = [ Hours::Days.first_counted_date(user), ships_config.project_time_from ].compact.max
      names = HackatimeLink.where(user_id: user.id).select(:hackatime_project)
      [ HourEntry.where(user_id: user.id, hackatime_project: names, local_date: first..).sum(:seconds), 0 ].max
    end
  end
end
