module DevSimulator
  # Removes the simulated players (hca_uid "sim!...") and everything about them, one person at a time through
  # Privacy::Deleter, the same code the data-deletion API runs, so the database cascades to every table that references a
  # user (a new table is covered by test/models/privacy_schema_guard_test.rb). Nobody else's rows are touched.
  #
  # `clear_defeat: true` then UNDOES the latest defeat, so a local boss can be beaten again and again. The game never does that (a boss that fell
  # stays down, and its successor is already live), so this is a local-database tool. In one transaction, under the chain lock: the bosses that
  # came after the fallen one are deleted, newest first, and the fallen boss's `defeated_at` and `ended_at` are cleared, so it is the one live boss
  # again. Only unplayed successors are deleted: one that has ships (a real player's, since the simulated ones were just removed) is refused
  # and nothing is changed, because deleting it would delete somebody's hit. The refusal comes back in `undo_refused`; the players are gone
  # either way.
  class Reset
    Result = Data.define(:removed, :cleared_defeat, :undo_refused)

    def self.call(**args) = new(**args).call

    def initialize(clear_defeat: false)
      @clear_defeat = clear_defeat
    end

    def call
      DevSimulator.check_local_database!
      uids = DevSimulator.players.order(:id).pluck(:hca_uid)
      uids.each do |uid|
        Privacy::Deleter.new(Privacy::TokenVerifier::Subject.new(emails: [], slack_id: nil, identity_id: uid)).call(dry_run: false)
      end
      cleared, refused = @clear_defeat ? undo_latest_defeat : [ 0, nil ]
      live = Bosses::Current.live
      Bosses::Preview.forget(live) if live # the removed players' minutes were in the bar's lighter segment (Bosses::Preview, development)
      Result.new(removed: uids.size, cleared_defeat: cleared, undo_refused: refused)
    end

    private

    # [bosses brought back, why not]: one or zero of them.
    def undo_latest_defeat
      Boss.transaction do
        Bosses::Chain.lock!
        fallen = Boss.where.not(defeated_at: nil).order(:number).last
        next [ 0, nil ] unless fallen

        later = Boss.where("number > ?", fallen.number).order(number: :desc).to_a
        played = later.find { |boss| ::Ship.exists?(boss_id: boss.id) }
        next [ 0, "#{played.name} already has ships on it, so #{fallen.name}'s defeat was left as it is." ] if played

        later.each { |boss| Boss.where(id: boss.id).delete_all }
        Boss.where(id: fallen.id).update_all("defeated_at = NULL, ended_at = NULL, lock_version = lock_version + 1, updated_at = now()")
        [ 1, nil ]
      end
    end
  end
end
