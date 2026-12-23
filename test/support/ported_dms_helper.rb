require_relative "notifications_helper"
require_relative "dms_helper"
require_relative "bosses_helper"
require_relative "shop_helper"
require Rails.root.join("db/migrate/20261209172000_seed_ported_dms")

# Helpers for the ported DM tests (cheer, streak saver, milestones, plugin setup, conversions): the seeded messages (from the migration itself, so the tests
# check the copy that ships), players with counted days, and a settled ledger. Nothing here reaches Slack.
module PortedDmsHelper
  include NotificationsHelper
  include DmsHelper
  include BossesHelper
  include ShopTestHelper

  NOON = Time.utc(2026, 12, 9, 12, 0) # a Wednesday
  TODAY = Date.new(2026, 12, 9)
  KEYS = SeedPortedDms::MESSAGES.map { |message| message[:key] }.freeze

  # Seeds the ported messages (all off, as shipped); `on:` switches the named ones on.
  def seed_ported(on: [], holdout: nil)
    DmMessage.where(key: KEYS + %w[intro]).destroy_all
    ActiveRecord::Migration.suppress_messages { SeedPortedDms.new.up }
    # The lanes the pacing migration gave the messages that already existed (the seed migrations run before it, so re-seeding here gives the default).
    DmMessage.where(key: %w[cheer milestone_first_session milestone_halfway intro]).update_all(lane: "delight")
    DmMessage.where(key: %w[streak_saver]).update_all(lane: "critical", cooldown_hours: 0)
    DmMessage.where(key: Array(on).map(&:to_s)).find_each { |message| message.update!(enabled: true) }
    dm_row("cheer").update!(holdout_percent: holdout) if holdout
  end

  def dm_row(key) = DmMessage.find_by!(key: key)

  # A player who finished onboarding long enough ago that every test date counts (first counted date Nov 1).
  def player(**attrs)
    user = create_user(**attrs)
    user.update_columns(signed_up_on: Date.new(2026, 11, 1))
    user
  end

  # A manual credit on a local date (manual time always counts toward the game), recorded at `at`.
  def code(user, date, minutes, at: nil)
    entry = add_hours(user, date, minutes * 60)
    entry.update_columns(recorded_at: at) if at
    entry
  end

  # The player coded `minutes` on each of the `days` days before today, then those days are settled (through noon today, so yesterday is settled).
  def streak_of(user, days, minutes: 15, through: NOON)
    ((TODAY - days)...TODAY).each { |date| code(user, date, minutes) }
    Game::Settle.call(user, through: through)
  end

  def connect_hackatime(user, connected_at: NOON - 3.days, last_synced_at: NOON - 1.hour, **attrs)
    HackatimeConnection.create!({ user: user, hackatime_uid: SecureRandom.random_number(10**9).to_s, access_token: "t", scopes: "profile read",
                                  connected_at: connected_at, last_synced_at: last_synced_at }.merge(attrs))
  end

  # The text a queued send would be delivered with (nil when it cannot be filled in).
  def text_of(send) = Dms::Content.for_send(send)&.text
end
