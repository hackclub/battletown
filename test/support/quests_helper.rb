require_relative "bosses_helper"

# Helpers for the quest tests. Tests that create quests freeze the clock with `travel_to QuestsHelper::NOW` so nothing depends on the real date.
module QuestsHelper
  include BossesHelper

  WEEK_START = BossesHelper::EVENT_START
  WEEK_END = WEEK_START + 6
  NOW = Time.utc(2026, 11, 16, 12)
  TODAY = Date.new(2026, 11, 16)

  # A hand-written daily quest that goes live on `starts_on`. Saved without validation so a test can make one that is already live or over
  # (the admin form could not: a quest can't be scheduled for a day that is over).
  def make_quest(starts_on: TODAY, title: "Add a duck #{SecureRandom.hex(3)}", description: "Add a feature involving ducks to your project.", difficulty: "medium")
    Quest.new(starts_on: starts_on, title: title, description: description, difficulty: difficulty).tap { |quest| quest.save!(validate: false) }
  end

  # A signed-up, onboarded user whose sign-up date is before the quests.
  def quest_user(time_zone: "UTC", created_on: Date.new(2026, 11, 1))
    user = User.create!(hca_uid: "ident!quest-#{SecureRandom.hex(6)}", created_at: Time.utc(created_on.year, created_on.month, created_on.day, 12))
    user.update_columns(time_zone: time_zone, signed_up_on: Hours::Days.local_date(user.created_at, time_zone), onboarded_at: user.created_at + 1.hour, onboarding_step: 4)
    user
  end

  # One ledger row of coded time, recorded at a chosen instant (HourEntry#recorded_at is when it reached the ledger).
  def code_at(user, date, seconds, recorded_at: nil)
    entry = HourEntry.create!(user: user, local_date: date, seconds: seconds, source: "manual", note: "test", idempotency_key: SecureRandom.hex(8))
    HourEntry.where(id: entry.id).update_all(recorded_at: recorded_at) if recorded_at
    entry
  end

  # Replaces a module function for a block (minitest 6 has no `stub`), and puts the original back afterwards.
  def with_replaced(object, name, replacement)
    original = object.method(name)
    object.define_singleton_method(name) { |*args, **opts, &block| replacement.call(*args, **opts, &block) }
    yield
  ensure
    object.define_singleton_method(name, original)
  end
end
