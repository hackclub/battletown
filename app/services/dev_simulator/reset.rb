module DevSimulator
  # Removes the simulated players (hca_uid "sim!...") and everything about them, one person at a time through
  # Privacy::Deleter, the same code the data-deletion API runs, so the database cascades to every table that references a
  # user (a new table is covered by test/models/privacy_schema_guard_test.rb). Nobody else's rows are touched.
  #
  # `clear_defeat: true` also clears `defeated_at` on the bosses of this week (the one whose calendar week covers `today`, and the one live now).
  # The game never does that (a boss that fell stays down), but without it a local boss could be beaten only once per week; it is off unless
  # asked for. It also UNDOES a spawn: the boss that took over goes back to the queue (and, if it had fallen too, is brought back with its
  # own successor the same way), so the defeated boss is live again and nobody is left with two bosses live.
  class Reset
    Result = Data.define(:removed, :cleared_defeat)

    def self.call(**args) = new(**args).call

    def initialize(today:, clear_defeat: false, now: Time.current)
      @today = today
      @clear_defeat = clear_defeat
      @now = now
    end

    def call
      DevSimulator.check_local_database!
      uids = DevSimulator.players.order(:id).pluck(:hca_uid)
      uids.each do |uid|
        Privacy::Deleter.new(Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: uid)).call(dry_run: false)
      end
      Result.new(removed: uids.size, cleared_defeat: @clear_defeat ? clear_defeat : 0)
    end

    private

    def clear_defeat
      Boss.transaction do
        ids = Boss.where.not(defeated_at: nil)
                  .where("(bosses.starts_on <= :day AND bosses.ends_on >= :day) OR (#{Boss::WINDOW_START_SQL} <= :now AND #{Boss::WINDOW_END_SQL} > :now)", day: @today, now: @now.utc)
                  .order(:starts_on).pluck(:id)
        ids.sum do |id|
          boss = Boss.without_art_content.lock.find(id)
          boss.defeated_at ? revert(boss) : 0 # an earlier one's undo may have brought this one back already
        end
      end
    end

    # Brings a fallen boss back to life. Its successor (the boss that spawned at the instant it closed) is sent back first: undone itself when
    # it had fallen too, then returned to the queue (spawned_at cleared BEFORE the fallen boss's closed_at, so two windows never overlap).
    # Returns how many bosses were brought back.
    def revert(boss)
      brought_back = 1
      successor = boss.closed_at && Boss.without_art_content.lock.find_by(spawned_at: boss.closed_at)
      if successor
        brought_back += revert(successor) if successor.defeated_at
        Boss.where(id: successor.id).update_all("spawned_at = NULL, lock_version = lock_version + 1, updated_at = now()")
      end
      Boss.where(id: boss.id).update_all("defeated_at = NULL, closed_at = NULL, lock_version = lock_version + 1, updated_at = now()")
      brought_back
    end
  end
end
