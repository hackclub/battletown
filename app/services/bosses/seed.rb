module Bosses
  # First boot and the cutover: makes sure the chain has what it needs. Idempotent and never overwrites staff's work.
  #
  #   Seed.prepare   the settings row (health and base rate from config/game.yml) and, ONCE, the default silly names. `names_seeded_at` on
  #                  the settings row records it, so a name staff deleted never comes back; the claim is one conditional UPDATE, so two
  #                  processes cannot both add them
  #   Seed.call      prepare, and when there is no boss at all the first one through the same spawn path as every other (Spawn.ensure_live)
  #
  # The pictures are not seeded: with none in the library bosses use the built-in art, and staff upload their own at /admin/bosses/images.
  module Seed
    Result = Data.define(:names_added, :boss)

    module_function

    def prepare
      BossSetting.current
      Boss.transaction(requires_new: true) do
        claimed = BossSetting.where(id: BossSetting::ID, names_seeded_at: nil).update_all(names_seeded_at: Time.current)
        claimed == 1 ? DefaultNames.all.count { |name| BossName.create(name: name).persisted? } : 0
      end
    end

    # Returns a Result: how many names were added and the boss that was spawned (nil when the chain already had one).
    def call(now: Time.current)
      added = prepare
      boss = Spawn.ensure_live(now: now) if Boss.none?
      Result.new(names_added: added, boss: boss)
    end
  end
end
