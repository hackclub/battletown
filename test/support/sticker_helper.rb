require "test_helper"

# Helper for tests that claim the free sticker, which opens after 15 counted coded minutes (Shop::StickerUnlock).
module StickerTestHelper
  # Coded time enough to unlock the free sticker (Shop::StickerUnlock): counted time from the user's first counted date, 15 minutes by default.
  # Safe to call twice (each call adds a ledger row, so the total only grows).
  def unlock_sticker!(user, seconds: Shop::StickerUnlock::Config.current.unlock_seconds)
    HourEntry.create!(user: user, local_date: Hours::Days.first_counted_date(user), seconds: seconds, source: "manual", note: "sticker unlock test",
                      idempotency_key: "sticker-unlock-#{SecureRandom.hex(6)}")
    user
  end
end
