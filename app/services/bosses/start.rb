module Bosses
  # The admin's "Start the chain" button (Admin::BossesController#create), as a service so its lock order can be tested.
  #
  # The audit row's `actor_id` is a foreign key to users, so writing it needs a lock on the staff member's user row, and Ships::Submit takes
  # that same row FOR UPDATE first thing when that person ships. The documented order is user -> project -> ship -> chain (Bosses::Chain), so
  # the user row is locked BEFORE `Spawn.ensure_live` takes the chain lock: holding the chain lock and then waiting for the user row would be a
  # cycle with the staff member's own submit. Nothing is written when a boss is already live.
  #
  # Returns the boss that was started, or nil when one was live (somebody else, or the hourly job, got there first). Raises Chain::Busy when
  # the chain lock is not free in time; nothing is written then.
  module Start
    module_function

    def call(actor:)
      Boss.transaction do
        User.lock.find(actor.id)
        next if Boss.live.exists?

        Spawn.ensure_live.tap do |boss|
          AdminAudit.record!(actor: actor, action: "boss_started", subject: boss, metadata: { boss_id: boss.id, boss_image_id: boss.boss_image_id, hp: boss.hp }) if boss
        end
      end
    end
  end
end
