require "test_helper"

# Builders for the ship event tests: an event, and ships in any state at any submit time, written straight to the table (the services that make a ship
# are tested elsewhere; here only status, seconds and the submit time matter).
module ShipEventsHelper
  EVENT_START = Time.utc(2026, 12, 20, 12, 0, 0)
  EVENT_END = Time.utc(2026, 12, 27, 12, 0, 0)

  # The prize of the event (a shop item of kind `event`): the migration adds it to a live database and db/seeds.rb to a fresh one, so a test makes its own.
  def ensure_event_prize!
    ShopItem.find_by(key: "event_sticker") || ShopItem.create!(key: "event_sticker", name: ShipEvents::PRIZE_NAME, description: "A limited-edition sticker.",
                                                                coins: 0, tier: "shop", kind: "event", position: ShopItem.maximum(:position).to_i + 1)
  end

  def make_event(**attributes)
    ensure_event_prize!
    ShipEvent.create!({ key: "ship_week_1", name: "Ship week", starts_at: EVENT_START, ends_at: EVENT_END, goal_seconds: 5 * 3600, prize_key: "event_sticker" }.merge(attributes))
  end

  # A ship of `user`'s with its own project, unless one is given. `approved` is the approved seconds (status approved only).
  def make_event_ship(user, status: "submitted", coded: 3600, approved: nil, submitted_at: EVENT_START + 1.day, project: nil)
    @event_ship_count = @event_ship_count.to_i + 1
    project ||= Project.create!(user: user, name: "Event project #{user.id}-#{@event_ship_count}", kind: "game")
    attributes = { user: user, project: project, status: status, description: "Built a thing", repo_url: "https://github.com/octo/thing#{@event_ship_count}",
                   coded_seconds: coded, window_start_date: submitted_at.to_date - 1, window_end_date: submitted_at.to_date,
                   daily_seconds: { submitted_at.to_date.iso8601 => coded }, submitted_at: submitted_at }
    attributes[:approved_seconds] = approved || coded if status == "approved"
    attributes[:reviewed_at] = submitted_at + 1.hour if %w[approved rejected changes_needed].include?(status)
    attributes[:rejection_reason] = "Needs work" if %w[rejected changes_needed].include?(status)
    Ship.create!(attributes).tap { |ship| ship.update_columns(submitted_at: nil) if status == "draft" }
  end

  # The claim order itself, at a chosen time (Progress reads when it was made).
  def make_claim(user, event, at: EVENT_START + 2.days, key: nil)
    Order.create!(user: user, prize_key: "event_sticker", prize_name: ShipEvents::PRIZE_NAME, coins: 0, kind: "event_sticker",
                  idempotency_key: key || event.order_key, created_at: at)
  end

  def progress_for(user, now: EVENT_START + 2.days, event: nil) = ShipEvents::Progress.for(user, now: now, event: event)
end
