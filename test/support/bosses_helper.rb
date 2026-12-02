require_relative "ship_images_helper"

# Shared helpers for the boss tests. Dates are fixed (week 1 of the event, config/game.yml weeks.starts_on) so nothing depends on the clock.
module BossesHelper
  include ShipImagesHelper

  HOUR = 3600
  # Friday 13 November 2026, the first day of week 1 (Game::Weeks.event_start), and a noon UTC inside that week: where tests put ships.
  EVENT_START = Date.new(2026, 11, 13)
  SHIP_TIME = Time.utc(2026, 11, 14, 12)

  # The live boss by default: 500 HP at 10 HP an hour (about 50 shipped hours), spawned when week 1 began. There can only be one live boss
  # (the database refuses a second), so a test that wants a chain gives the earlier bosses an `ended_at` (or `defeated_at`, which ends the
  # boss at the same instant, as a defeat does). `number` follows the chain unless given; the name is "Boss N" unless given.
  def make_boss(name: nil, hp: 500, hp_per_hour_milli: 10_000, spawned_at: Time.utc(2026, 11, 13), ended_at: nil, defeated_at: nil, number: nil, boss_image: nil)
    number ||= (Boss.maximum(:number) || 0) + 1
    Boss.create!(name: name || "Boss #{number}", hp: hp, hp_per_hour_milli: hp_per_hour_milli, spawned_at: spawned_at, number: number,
                 ended_at: ended_at || defeated_at, defeated_at: defeated_at, boss_image: boss_image)
  end

  # A picture in the boss library: a real WebP of a random flat colour (so every call is a different picture). `enabled: false` keeps it out of
  # the pool. The alt text is optional, as it is on upload.
  def make_boss_image(alt: "A test boss", enabled: true, width: 40, height: 20, color: Array.new(3) { rand(256) })
    content = solid(width, height, color).webpsave_buffer
    BossImage.create!(content: content, width: width, height: height, byte_size: content.bytesize, sha256: Digest::SHA256.hexdigest(content),
                      alt: alt, enabled: enabled)
  end

  # One ledger row holds at most a day, so a bigger total (hundreds of hours) is split over several rows. Returns the
  # last row written.
  def add_hours(user, date, seconds, source: "manual")
    sign = seconds.positive? ? 1 : -1
    chunks = seconds.abs.divmod(HourEntry::MAX_SECONDS).then { |full, rest| [ HourEntry::MAX_SECONDS ] * full + [ rest ] }.reject(&:zero?)
    chunks.map do |chunk|
      HourEntry.create!(user: user, local_date: date, seconds: sign * chunk, source: source, note: "test", idempotency_key: SecureRandom.hex(8))
    end.last
  end

  # Damages a boss the way the game does: a ship by `user` with `seconds` of coded time, SUBMITTED on `on` (a Date, taken as noon UTC, or a
  # Time), stamped with `boss` (the live boss by default, none for a draft or with `boss: nil`) and the damage multiplier `multiplier_milli`
  # (1000 is x1). Pass `status:` to make a ship that must not count ("draft", "withdrawn", "rejected") or one that counts at its approved hours
  # ("approved", with `approved_seconds:`, which defaults to all of them). Builds the row straight away (no hours ledger, no Ships::Submit),
  # on a project of the user's that has no open ship, or a new one, so it can be called many times for one user. Does not run the defeat
  # check: use Ships::Submit for that, or Bosses::Assign.settle yourself.
  def ship_damage(user, seconds, on: SHIP_TIME, status: "submitted", approved_seconds: nil, boss: :live, multiplier_milli: 1000)
    at = on.is_a?(Date) ? on.in_time_zone("UTC").change(hour: 12) : on
    project = user.projects.where.not(id: Ship.open_now.where(user_id: user.id).select(:project_id)).first || damage_project(user)
    day = at.utc.to_date
    boss = Boss.live.first if boss == :live
    attrs = { user: user, project: project, status: status, description: "Hit the boss.", repo_url: "https://github.com/octo/boss-hit",
              coded_seconds: seconds, window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => seconds },
              damage_multiplier_milli: multiplier_milli }
    attrs[:submitted_at] = at unless status == "draft"
    attrs[:boss_id] = boss&.id unless status == "draft"
    attrs.merge!(approved_seconds: approved_seconds || seconds, reviewed_at: at) if status == "approved"
    attrs.merge!(rejection_reason: "Not yet", reviewed_at: at) if status == "rejected"
    Ship.create!(attrs)
  end

  # A spare project for ship_damage that is not the user's active one. Skips validation so a test can make more than
  # Project::MAX_PER_USER of them.
  def damage_project(user)
    Project.new(user: user, name: "Damage #{SecureRandom.hex(4)}", kind: "game", active: false).tap { |project| project.save!(validate: false) }
  end
end
