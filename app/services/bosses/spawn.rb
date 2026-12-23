module Bosses
  # The next boss appears the moment the old one is defeated: no queue, no dates, no waiting state. Every spawn runs in the caller's transaction
  # under the chain lock (Bosses::Chain), so exactly one live boss exists before and after it.
  #
  #   Spawn.after(boss, at:)        the boss whose defeat was just recorded gets its successor, copied from the pools and the settings
  #   Spawn.after(nil, at:)         the first boss of an empty chain
  #   Spawn.ensure_live(now:)       the safety net: starts the chain when there is no boss, spawns after a boss that ended without a successor,
  #                                 and records a defeat that was missed (the live boss's damage already reaches its health). Safe to call as
  #                                 often as you like, from any number of threads (the hourly sync, `bosses:ensure_live`, the admin Start
  #                                 button and the cutover).
  #
  # A new boss copies a random enabled picture and a random name (Bosses::Pool) and the health and base rate of the "next boss" settings
  # (BossSetting, read WITHOUT a lock so a spawn never waits on an admin edit) onto its own row, so editing those later never changes a boss
  # that exists. There is no overflow: the ship that killed a boss counts for that boss only and the successor starts at full health.
  module Spawn
    module_function

    # Creates the successor of `predecessor` (nil: the chain starts here) and returns it. A failure belongs to the caller's transaction, which
    # rolls the defeat back with it, EXCEPT a picture that an admin deleted between the pick and the insert (the library delete only refuses
    # pictures a boss already uses, and it does not take the chain lock): that must never lose a defeat, so the insert is retried with a fresh
    # pick and finally with no picture (the built-in placeholder art, as when no picture is enabled).
    def after(predecessor, at: Time.current)
      previous = predecessor || Boss.order(:number).last
      number = (Boss.maximum(:number) || 0) + 1
      image_id, name = Pool.pick(previous: previous, number: number)
      settings = BossSetting.current
      create = lambda do |picture_id|
        # A savepoint of its own: a refused insert would otherwise leave the caller's whole transaction aborted.
        Boss.transaction(requires_new: true) do
          Boss.create!(number: number, name: name, boss_image_id: picture_id, hp: settings.next_hp, hp_per_hour_milli: settings.next_hp_per_hour_milli,
                       spawned_at: at.round(6))
        end
      end
      begin
        create.call(image_id)
      rescue ActiveRecord::InvalidForeignKey
        begin
          create.call(Pool.pick(previous: previous, number: number).first)
        rescue ActiveRecord::InvalidForeignKey
          create.call(nil)
        end
      end
    end

    # Returns the boss that was spawned, or nil when the chain was healthy (or somebody else healed it first).
    def ensure_live(now: Time.current)
      now = now.round(6)
      Boss.transaction(requires_new: true) do
        Chain.lock!
        newest = Boss.order(:number).last
        if newest.nil? || newest.ended_at
          after(newest, at: now)
        elsif BossMath.defeated?(Damage.for(newest), newest.hp_seconds)
          check = CheckDefeat.new(newest)
          check.call(at: now)
          check.spawned
        end
      end
    rescue ActiveRecord::RecordNotUnique
      nil # the unique indexes refused a second live boss or number: somebody got there first, which is what we wanted
    end
  end
end
