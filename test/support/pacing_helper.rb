require_relative "notifications_helper"
require_relative "dms_helper"
require_relative "ships_test_support"
require_relative "ported_dms_helper"
require Rails.root.join("db/migrate/20261209171000_seed_commit_and_ship_dms")

# Helpers for the DM pacing tests (Dms::Pacing): a player with a project and a linked Hackatime project, every engine message seeded (and switched on), coding
# that arrives in hourly slices like the real sync, and a decider run that delivers what it queued through the real dispatcher with a fake adapter. Nothing here
# reaches Slack, and no real player is ever messaged.
module PacingHelper
  include PortedDmsHelper
  include ShipsTestSupport

  APP = "https://battletown.example".freeze

  # Both helpers define `code`; the streak and day tests here mean the ported one (minutes of manual time on a local date).
  def code(user, date, minutes, at: nil) = PortedDmsHelper.instance_method(:code).bind_call(self, user, date, minutes, at: at)

  # Seeds the messages the decider can send, all switched on. The two ship-ladder steps come from the migration itself.
  def seed_pacing(on: :all)
    seed_ported
    SeedCommitAndShipDms::MESSAGES.each do |message|
      next if DmMessage.exists?(key: message[:key])

      row = create_dm(key: message[:key], variants: message[:variants].map { |label, body| { label: label, body: body, buttons: message[:buttons] } },
                      trigger: "after_sync", cooldown_hours: message[:cooldown], preference_kind: "ship_reminder")
      row.update!(enabled: false)
    end
    ActiveRecord::Migration.suppress_messages do
      require Rails.root.join("db/migrate/20261210090000_add_dm_pacing")
      require Rails.root.join("db/migrate/20261210090100_seed_ship_ladder_dms")
      SeedShipLadderDms.new.up unless DmMessage.exists?(key: "ship_last_call")
    end
    keys = on == :all ? DmMessage.where.not(key: "intro").pluck(:key) : Array(on).map(&:to_s)
    DmMessage.where(key: keys).update_all(enabled: true)
    DmMessage.where(key: "intro").update_all(enabled: false)
    DmMessage.where(key: %w[cheer milestone_first_session milestone_halfway intro]).update_all(lane: "delight")
    DmMessage.where(key: %w[ship_reminder_dm ship_last_call ship_costing streak_saver]).update_all(lane: "critical", cooldown_hours: 0)
    DmMessage.update_all(holdout_percent: 0)
  end

  # A player with an active project linked to a Hackatime project, a Slack id and a time zone (UTC: wall time is local time in every test).
  def pacing_player(**attrs)
    user = player(**{ prize_key: "tshirt", time_zone: "UTC" }.merge(attrs))
    user.update_columns(slack_id: "U#{SecureRandom.hex(4).upcase}")
    @project = make_project(user)
    user
  end

  # Coding as the sync credits it: one ledger row per `step` minutes from `from`, each recorded at its own time (a sync at :05 credits the hour before).
  def coded(user, from:, minutes:, step: 5)
    at = from
    left = minutes
    while left.positive?
      slice = [ step, left ].min
      HourEntry.create!(user: user, local_date: at.to_date, seconds: slice * 60, source: "hackatime", hackatime_project: "space-farm",
                        idempotency_key: SecureRandom.hex(8), recorded_at: at + slice.minutes)
      at += slice.minutes
      left -= slice
    end
  end

  # The proposal's stories use a 6 hour line (game.yml has 5, and 10 for a first ship): tests that need it run under this.
  def with_line(hours)
    config = Game::Config.current.with(deflation_start_seconds: hours * 3600, first_ship_deflation_start_seconds: hours * 3600)
    stub_method(Game::Config, :current, -> { config }) { yield }
  end

  def commit_off!
    stub_method(Github::Commits, :since, ->(**) { Github::Result.new(status: :no_connection, commits: [], repo: nil) }) { yield }
  end

  # A fake Slack that gives every DM its own channel and timestamp, as Slack does (the living message edits by them).
  class PacingAdapter < NotificationsHelper::FakeAdapter
    def deliver_dm(slack_id:, text:, blocks: nil)
      super
      Notifications::Slack::Result.success(channel: "D#{slack_id}", ts: "1760000000.#{format('%06d', @calls.size)}")
    end
  end

  def adapter = (@adapter ||= PacingAdapter.new)

  # Runs the decider at `now` (the clock is moved there) and delivers whatever it queued; returns the DmSend (or nil) and fills @adapter with what Slack saw.
  def decide_at(user, now, trigger: :sync, deliver: true)
    travel_to now
    result = nil
    with_env("NOTIFICATIONS_ENABLED" => "true", "APP_URL" => APP) { run_decider(user, now, trigger, deliver) { |found| result = found } }
    result&.send
  end

  def run_decider(user, now, trigger, deliver)
    result = nil
    with_line(@line_hours || 6) do
      commit_off! do
        stub_method(Notifications::Slack, :adapter, -> { adapter }) do
          Dms::Pacing::Config.reset!
          result = Dms::Pacing::Decider.call(user, now: now, trigger: trigger, enabled: true)
          deliver!(now + 1.minute) if deliver && result&.send
        end
      end
    end
    yield result
  end

  # The real dispatcher with the fake adapter (NOTIFICATIONS_ENABLED on, as it is for the test only).
  def deliver!(now)
    with_env("NOTIFICATIONS_ENABLED" => "true", "APP_URL" => APP) { Notifications::Dispatcher.run(now: now, adapter: adapter) }
  end

  # The player taps "I've committed" (the commit pop-up's own button) at `at`.
  def pressed_committed(user, at)
    CommitSkip.create!(user: user, project: user.active_project, kind: "committed", created_at: at)
  end

  # The player ships what is in the window, at `at` (a counted ship covering `seconds` of coding up to that local date). The clock is moved to `at`.
  def shipped(user, at, seconds)
    travel_to at
    day = at.to_date
    insert_ship_sql!(raw_ship_values(user, user.active_project, status: "submitted", coded_seconds: seconds, window_start_date: day - 14, window_end_date: day,
                                     daily_seconds: { day.to_s => seconds }.to_json, hackatime_projects: "{space-farm}", submitted_at: at.utc.strftime("%Y-%m-%d %H:%M:%S"),
                                     created_at: at.utc.strftime("%Y-%m-%d %H:%M:%S"), updated_at: at.utc.strftime("%Y-%m-%d %H:%M:%S")))
    Ship.where(user_id: user.id).order(:id).last
  end

  def sent_keys = DmSend.where(status: "sent").order(:id).map { |send| send.dm_message.key }

  def decision_for(send) = DmDecision.find_by(send_id: send.id)
end
