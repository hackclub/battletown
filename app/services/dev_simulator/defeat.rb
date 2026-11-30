module DevSimulator
  # "Defeat this boss": one simulated player ships exactly the hours the live boss has left, so it falls and the next queued boss spawns
  # (Bosses::Spawn), which is what the stage's swap to the new boss is tried out with. The ship is a plain submitted row (like the
  # ones the boss tests make: no hours ledger, no coins), then the same two calls Ships::Submit makes after it commits:
  # Bosses::CheckDefeat.for_ship and Bosses::Live.ship_submitted, so the defeat, the spawn and the live broadcast are the real ones.
  #
  # Needs at least one simulated player (it is their ship), and a boss that is live and standing.
  class Defeat
    Result = Data.define(:boss_name, :spawned_name, :seconds)

    def self.call(**args) = new(**args).call

    def initialize(now: Time.current)
      @now = now
    end

    def call
      DevSimulator.check_local_database!
      boss = Bosses::Current.at(@now)
      raise Refused, "There is no boss live right now, so there is nothing to defeat. Add one at /admin/bosses." if boss == :none
      raise Refused, "#{boss.name} is already defeated#{queue_hint}." if boss.defeated_at

      player = DevSimulator.players.order(:id).first
      raise Refused, "No players yet: create some first." unless player

      seconds = [ Bosses::BossMath.remaining(Bosses::Damage.for(boss), boss.hp_seconds), 60 ].max
      ship = write_ship(player, seconds)
      defeated = Bosses::CheckDefeat.for_ship(ship)
      Bosses::Live.ship_submitted(ship, defeated: defeated)
      spawned = Bosses::Current.at(Time.current)
      Result.new(boss_name: boss.name, spawned_name: (spawned.name if spawned != :none && spawned.id != boss.id), seconds: seconds)
    end

    private

    def queue_hint = Boss.queued(@now).none? ? ". Nobody is queued: add a boss at /admin/bosses" : ""

    def write_ship(player, seconds)
      project = Project.new(user: player, name: "Sim defeat #{SecureRandom.hex(3)}", kind: "game", active: false)
      project.save!(validate: false) # a player holds at most Project::MAX_PER_USER; this one is only here to own the ship
      day = Time.current.utc.to_date
      ::Ship.create!(user: player, project: project, status: "submitted", description: "A simulated ship that finishes the boss.", repo_url: "https://github.com/sim-players/sim-defeat",
                     coded_seconds: seconds, window_start_date: day, window_end_date: day, daily_seconds: { day.iso8601 => seconds }, submitted_at: Time.current)
    end
  end
end
