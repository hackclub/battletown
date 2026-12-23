module Privacy
  # Deletes everything this app holds about a data subject (projects/battletown/specs/privacy-api.md). The users row is deleted and the
  # database cascades to every table that references it (schema guard: test/models/privacy_schema_guard_test.rb).
  # A dry run uses the exact same code: it really deletes inside a transaction, reads how many rows each table
  # lost, then rolls back, so the numbers an operator reviews are the numbers the real run produces.
  #
  # Counts are per table name, taken from Postgres's own per-transaction delete counters (cascades included).
  # They contain no personal data.
  class Deleter
    # `stored_objects` is how many pictures this person has in object storage (R2): not rows, so it is not in `deleted`. The real run writes each one
    # to the r2_deletions outbox before the rows cascade away; the dry run counts the same ones and rolls that back. It never reaches the API's JSON.
    Result = Data.define(:found, :deleted, :retained, :stored_objects) do
      def initialize(found:, deleted:, retained:, stored_objects: 0) = super
    end

    # Records that are kept (detached from the person) because other people depend on them. None exist yet. A rule is
    # { type: "...", reason: "...", count: ->(user_ids) { Integer } }; the response lists each non-zero one as
    # { type:, count:, reason: }. A rule that keeps rows must also stop the cascade from deleting them.
    RETENTION_RULES = [
      {
        type: "admin_audit_events",
        reason: "Staff accountability trail about the person's orders, projects and similar records: action names, record ids, amounts and reason codes only. " \
                "It holds no name or contact detail and nothing links the ids to a person once their account is gone.",
        count: ->(user_ids) { AdminAudit::Retained.about_records_of(user_ids).count }
      }
    ].freeze

    # The yeeter gives up after 15 seconds, so asking Hackatime to revoke tokens gets a short leash: each call times
    # out after REVOKE_TIMEOUT seconds and no new call starts once REVOKE_BUDGET seconds have gone.
    REVOKE_TIMEOUT = 2
    REVOKE_BUDGET = 5

    def initialize(subject)
      @subject = subject
    end

    def call(dry_run:)
      user_ids = SubjectFinder.new(@subject).user_ids
      return Result.new(found: false, deleted: {}, retained: []) if user_ids.empty?

      revoke_hackatime_tokens(user_ids) unless dry_run
      revoke_hca_tokens(user_ids) unless dry_run
      result = nil
      # requires_new: a real transaction (or savepoint) so the dry-run rollback below is always honoured.
      ActiveRecord::Base.transaction(requires_new: true) do
        before = delete_counters
        retained = retained_records(user_ids)
        # Audit rows ABOUT the person (a coin or hours adjustment with its typed reason, a profile view) are deleted with them.
        # They have no foreign key (the subject is a type and an id), so the cascade cannot do it. Rows made BY the person (a
        # staff member) stay with no actor, and rows about their orders and projects stay (see RETENTION_RULES).
        AdminAudit::Retained.about_person(user_ids).delete_all
        # Addresses typed into the landing sign-up box: the cascade takes the row linked to the account; this also takes a row for the same
        # address that never got linked (typed again, or typed in another case), so no lead for the person is left.
        SignupLead.where(email: lead_emails(user_ids)).delete_all
        # Terra's list of participants (staff load it by email, stored only as a keyed digest; it has no key to users): the row for the person's address goes too. A bonus already paid stays in the
        # ledger, which cascades with the account like every other coin row.
        YswsParticipant.where(email_digest: lead_emails(user_ids).filter_map { |email| YswsParticipant.digest(email) }).delete_all
        stored_objects = queue_stored_objects(user_ids)
        removed = User.where(id: user_ids).delete_all
        Team.sweep_empty! # a team whose last member was just deleted goes too (memberships cascaded)
        deleted = delete_counters.to_h { |table, count| [ table, count - before.fetch(table, 0) ] }.select { |_, count| count.positive? }
        # The counters must account for every user we meant to delete; if not, refuse rather than report wrongly.
        raise "delete counters disagree with the users deleted" unless removed == user_ids.size && deleted["users"] == removed

        result = Result.new(found: true, deleted: deleted.sort.to_h, retained: retained, stored_objects: stored_objects)
        raise ActiveRecord::Rollback if dry_run
      end
      finish_stored_objects(result) unless dry_run
      result
    end

    private

    def lead_emails(user_ids)
      (User.where(id: user_ids).pluck(:email) + @subject.emails).compact.map { |e| e.to_s.strip.downcase }.uniq
    end

    # A cascade deletes rows, never the objects they point at, so every R2 key of the person's rows goes to the outbox here, in this transaction,
    # BEFORE the users row (and with it the rows) is deleted. The rows are locked first (the users row too: a child insert takes a share lock on
    # its parent), so a picture written while we run cannot slip in after the keys were read; its writer waits, then finds the person gone.
    # A dry run does all of it and rolls it back with everything else, so the number reported is the number a real run queues.
    def queue_stored_objects(user_ids)
      User.where(id: user_ids).lock.pluck(:id)
      ImageStore::Deletions.scopes_for_users(user_ids).each { |scope| scope.lock.pluck(:id) }
      count = ImageStore::Deletions.count_for_users(user_ids)
      ImageStore::Deletions.enqueue_for_users(user_ids)
      count
    end

    # After a real run committed: delete the objects soon rather than at the next scheduled r2:drain. Count only in the log.
    def finish_stored_objects(result)
      return unless result.stored_objects.positive?

      Rails.logger.info("privacy queued #{result.stored_objects} stored image object(s) for deletion")
      ImageStore::Deletions.drain_later
    end

    # Best effort, before the delete (the tokens are gone after it) and outside its transaction. Hackatime being down
    # or slow, or a token that cannot be read, never blocks the deletion. Never on a dry run (or an export).
    def revoke_hackatime_tokens(user_ids)
      deadline = Time.current + REVOKE_BUDGET
      HackatimeConnection.where(user_id: user_ids).find_each do |connection|
        [ connection.access_token, connection.refresh_token ].compact_blank.each do |token|
          break if Time.current >= deadline

          Hackatime::Client.revoke(token, timeout: REVOKE_TIMEOUT)
        end
      rescue StandardError
        next
      end
    rescue StandardError
      nil
    end

    # The sign-in token kept for the checkout's addresses (HcaCredential), same rules: best effort, before the delete, never on a dry
    # run. Hca::TokenRevoker has a budget of its own (4 s), after Hackatime's. The row itself goes with the user, so the counts match.
    def revoke_hca_tokens(user_ids)
      Hca::Credentials.revoke(HcaCredential.tokens_for(user_ids))
    rescue StandardError
      nil
    end

    def delete_counters
      ActiveRecord::Base.connection.select_rows(
        "SELECT relname, n_tup_del FROM pg_stat_xact_user_tables WHERE schemaname = current_schema()"
      ).to_h { |table, count| [ table, count.to_i ] }
    end

    def retained_records(user_ids)
      RETENTION_RULES.filter_map do |rule|
        count = rule.fetch(:count).call(user_ids)
        { type: rule.fetch(:type), count: count, reason: rule.fetch(:reason) } if count.positive?
      end
    end
  end
end
