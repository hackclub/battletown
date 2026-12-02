module DevSimulator
  # "Defeat this boss": one simulated player ships exactly the hours the live boss needs to fall, so the next boss appears at once (the chain
  # spawns it in the same transaction), which is what the stage's swap to the new boss is tried out with. The ship is a plain submitted row (like
  # the ones the boss tests make: no hours ledger, no coins) but it goes through the chain the way Ships::Submit sends a real one: the boss chain
  # lock, Bosses::Assign.attach (the live boss and the damage multiplier of the moment), the save and Bosses::Assign.settle (the defeat and the
  # successor), then Bosses::Live.ship_submitted, so the defeat, the spawn and the live broadcast are the real ones.
  #
  # What the boss has left is health in HP-seconds and a ship deals its seconds times the multiplier it is stamped with, so the ship holds
  # ceil(left * 1000 / multiplier_milli) raw seconds (at least a minute). Rounding UP is what guarantees the kill: the boss's damage is floored
  # once over the whole sum, so a ship rounded down could leave it a hair short.
  #
  # Needs at least one simulated player (it is their ship) and a live boss.
  class Defeat
    Result = Data.define(:boss_name, :spawned_name, :seconds, :damage)

    MIN_SECONDS = 60
    MAX_SECONDS = 2_147_483_647 # what the ships.coded_seconds column (a 4-byte integer) can hold

    def self.call(**args) = new(**args).call

    def initialize(now: Time.current)
      @now = now
    end

    def call
      DevSimulator.check_local_database!
      raise Refused, "There is no boss yet, so there is nothing to defeat. Run bin/rails bosses:ensure_live or start the chain at /admin/bosses." unless Bosses::Current.live

      player = DevSimulator.players.order(:id).first
      raise Refused, "No players yet: create some first." unless player

      ship = outcome = nil
      ::Ship.transaction do
        ship = build_ship(player)
        boss = Bosses::Assign.attach(ship)
        write_hours(ship, seconds_to_finish(boss, ship.damage_multiplier_milli))
        ship.save!
        outcome = Bosses::Assign.settle(ship)
        # The defeat did not go through (settle logs why): roll the ship back too, so a failed click leaves the database as it was.
        raise Refused, "The defeat could not be recorded, so nothing was changed. The server log says why." unless outcome.defeated? && outcome.successor
      end
      Bosses::Live.ship_submitted(ship, defeated: true)
      Result.new(boss_name: outcome.boss.name, spawned_name: outcome.successor.name, seconds: ship.coded_seconds,
                 damage: ship.coded_seconds * ship.damage_multiplier_milli / 1000)
    end

    private

    # A project of the player's own to hold the ship; a player holds at most Project::MAX_PER_USER, and this one is only here to own the ship.
    def build_ship(player)
      project = Project.new(user: player, name: "Sim defeat #{SecureRandom.hex(3)}", kind: "game", active: false)
      project.save!(validate: false)
      ::Ship.new(user: player, project: project, status: "submitted", description: "A simulated ship that finishes the boss.",
                 repo_url: "https://github.com/sim-players/sim-defeat", submitted_at: @now, coded_seconds: MIN_SECONDS,
                 window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => MIN_SECONDS })
    end

    def day = @now.utc.to_date

    def write_hours(ship, seconds)
      ship.coded_seconds = seconds
      ship.daily_seconds = { day.iso8601 => seconds }
    end

    def seconds_to_finish(boss, multiplier_milli)
      left = Bosses::BossMath.remaining(Bosses::Damage.for(boss), boss.hp_seconds)
      seconds = [ (left * 1000).ceildiv(multiplier_milli), MIN_SECONDS ].max
      # The biggest health at the slowest rate needs a million hours; no ship holds that, and a RangeError from the save would be a 500.
      raise Refused, "#{boss.name} needs too many hours for one ship to finish it (#{seconds / 3600} h)." if seconds > MAX_SECONDS

      seconds
    end
  end
end
