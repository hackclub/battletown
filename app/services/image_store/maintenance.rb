module ImageStore
  # What the operator tasks (backfill, verify, restore, sweep) share: the names the owner types for a table, a lock so two runs of one task never
  # overlap, and the safe way to throw away an object a task put and then did not use. Counts and state words only, like the tasks themselves.
  module Maintenance
    # The table names the tasks accept (TABLE=...). `bosses_art` is the dead bosses.art_* picture family (Slots::LEGACY), which nothing reads at
    # runtime but which the owner asked to have in R2 too.
    TABLES = {
      "ship_images" => Slots::SHIP,
      "boss_images" => Slots::BOSS,
      "shop_items" => Slots::SHOP,
      "shop_options" => Slots::OPTION,
      "slack_profiles" => Slots::AVATAR,
      "bosses_art" => Slots::LEGACY
    }.freeze
    # Least personal first: the order the runbook recommends for a backfill.
    ORDER = %w[shop_items shop_options boss_images bosses_art slack_profiles ship_images].freeze

    module_function

    # The (name, slot) pairs for TABLE=...: one table, or every table for "all". nil for a name that is not one of them.
    def resolve(name)
      name = name.to_s.strip
      return ORDER.map { |table| [ table, TABLES.fetch(table) ] } if name == "all"

      TABLES.key?(name) ? [ [ name, TABLES.fetch(name) ] ] : nil
    end

    # Runs the block when no other session holds the task's lock, and returns true; returns false (without running it) when one does. A session
    # advisory lock, so it spans processes and is released even if the block raises. (The same session asking twice would be let in: a task is one
    # process, so that never matters outside tests.)
    def with_lock(task)
      key = Zlib.crc32("battletown:#{task}")
      ApplicationRecord.connection_pool.with_connection do |connection|
        return false unless connection.select_value("SELECT pg_try_advisory_lock(#{key})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{key})")
        end
        true
      end
    end

    # An object that a task put and no row ended up using: delete it now, and when R2 cannot be reached write it to the outbox so the drain does.
    # (The sweeper is the last backstop.) Never raises.
    def discard(key)
      ImageStore.delete(key, profile: :batch)
    rescue ImageStore::Error
      begin
        Deletions.enqueue([ key ])
      rescue StandardError => error
        Rails.logger.error("ImageStore: could not queue a stray object for deletion (#{error.class}); the sweeper will find it")
      end
    end

    # The rows of one slot in id order, `batch` at a time, as [id, *columns] arrays (never the bytes). Walks by id, so a row that stays a candidate
    # (a failure) is not seen twice in one run.
    def each_batch(scope, columns, batch:)
      last_id = 0
      loop do
        rows = scope.where("#{scope.table_name}.id > ?", last_id).order(:id).limit(batch).pluck(:id, *columns)
        break if rows.empty?

        yield rows
        last_id = rows.last.first
      end
    end
  end
end
