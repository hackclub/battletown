# Helpers for the staged NPS timing tests (Nps::Asks, flag `nps_stages`): players that count as participants, hours credited the way the sync does it
# (Hours::Credit, which is where the asks open), and asks made directly.
module NpsStagesHelper
  HOUR = 3600

  # An onboarded player whose first counted date is early enough for any hours the tests credit.
  def stage_player(onboarded: Time.utc(2026, 11, 10, 12), **attrs)
    user = User.create!(hca_uid: "ident!stage#{SecureRandom.hex(4)}", onboarded_at: onboarded, time_zone: "UTC", **attrs)
    user.update_columns(signed_up_on: Date.new(2026, 11, 1)) # set on creation, so it is moved after
    user
  end

  # Credits counted time on a local date through the one ledger writer, which opens the asks. A new note and key every time.
  def credit_hours(user, seconds, date: Date.current)
    Hours::Credit.call(user: user, seconds: seconds, source: "manual", note: "test", idempotency_key: "nps-stages-#{SecureRandom.hex(6)}", local_date: date)
  end

  # An ask row made directly (flag on or off, no hours needed).
  def make_ask(user, stage, opened_at: Time.current, closed_at: nil, outcome: nil)
    NpsAsk.create!(user: user, stage: stage, opened_at: opened_at, closed_at: closed_at, outcome: outcome)
  end

  # Runs the block with `target.name` replaced by `impl` (the app has no stubbing library), then puts the real method back.
  def replacing(target, name, impl)
    original = target.method(name)
    target.define_singleton_method(name, &impl)
    yield
  ensure
    target.define_singleton_method(name, original)
  end

  def asks_of(user) = NpsAsk.where(user_id: user.id).index_by(&:stage)
end
