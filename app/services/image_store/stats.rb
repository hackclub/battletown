module ImageStore
  # Counts and state words for the admin page (/admin/r2) and `rake r2:status`: how many pictures each table keeps in R2 and in Postgres, what is
  # waiting to be deleted, the last runs of the maintenance tasks. Counts only, read-only, never an object key, id, bucket, account or host, and it
  # never reads a picture (the bytea columns are only tested for NULL).
  module Stats
    LABELS = {
      "ship_images" => "Ship screenshots",
      "boss_images" => "Boss pictures",
      "shop_items" => "Shop item pictures",
      "shop_options" => "Shop choice pictures",
      "slack_profiles" => "Slack profile pictures",
      "bosses_art" => "Old boss art (retired columns)"
    }.freeze
    # The JobRun names the page reports on.
    TASKS = { drain: "r2:drain", sweep: "r2:sweep", backfill: "r2:backfill", verify: "r2:verify" }.freeze

    # `in_r2` has a key; `postgres_only` has bytes and no key (what a backfill still has to move); `both` is a backfilled row (the Postgres copy is
    # kept); `r2_only` has a key and no bytes (a flag-on upload). `total` is every row that has a picture somewhere.
    Table = Data.define(:table, :label, :total, :in_r2, :postgres_only, :both, :r2_only, :percent_moved)
    LastRun = Data.define(:name, :at, :status, :counts)

    module_function

    def tables
      Maintenance::ORDER.map { |name| table(name, Maintenance::TABLES.fetch(name)) }
    end

    def table(name, slot)
      connection = slot.model.connection
      content = connection.quote_column_name(slot.content)
      key = connection.quote_column_name(slot.key)
      counts = slot.model.unscoped.pick(
        Arel.sql("COUNT(*) FILTER (WHERE #{content} IS NOT NULL OR #{key} IS NOT NULL)"),
        Arel.sql("COUNT(*) FILTER (WHERE #{key} IS NOT NULL)"),
        Arel.sql("COUNT(*) FILTER (WHERE #{content} IS NOT NULL AND #{key} IS NULL)"),
        Arel.sql("COUNT(*) FILTER (WHERE #{content} IS NOT NULL AND #{key} IS NOT NULL)"),
        Arel.sql("COUNT(*) FILTER (WHERE #{content} IS NULL AND #{key} IS NOT NULL)")
      ).map(&:to_i)
      total, in_r2, postgres_only, both, r2_only = counts
      Table.new(table: name, label: LABELS.fetch(name), total: total, in_r2: in_r2, postgres_only: postgres_only, both: both, r2_only: r2_only,
                percent_moved: total.zero? ? 100 : (in_r2 * 100 / total))
    end

    # The newest finished-or-running run of a task, or nil. `counts` are the integers the task recorded.
    def last_run(task)
      run = JobRun.where(name: TASKS.fetch(task)).order(started_at: :desc).first
      run && LastRun.new(name: run.name, at: run.finished_at || run.started_at, status: run.status, counts: run.counts || {})
    end

    # Everything the page shows, in one value.
    def snapshot(now: Time.current)
      config = Config.current
      {
        configured: config.configured?,
        problems: config.problems,
        endpoint_kind: config.endpoint_kind,
        flag: flag_state,
        breaker: ImageStore.breaker.state,
        tables: tables,
        deletions: Deletions.pending_stats(now: now),
        runs: TASKS.keys.index_with { |task| last_run(task) }
      }
    end

    # "on" (everyone), "off", or "partial" (on for a group, an actor or a share of people: a dogfood stage). Never raises: an unreadable flag store is "off".
    def flag_state
      state = Flipper[:r2_storage].state
      state == :conditional ? "partial" : state.to_s
    rescue ActiveRecord::ActiveRecordError
      "off"
    end
  end
end
