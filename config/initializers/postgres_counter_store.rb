# Rack::Attack's counters in production (config/initializers/rack_attack.rb, behind FailOpenCacheStore): one row per throttle key in
# `throttle_counters`, counted with ONE statement (INSERT ... ON CONFLICT DO UPDATE ... RETURNING). They used to live in Solid Cache, whose
# increment is four round trips (BEGIN, SELECT ... FOR UPDATE, an upsert, COMMIT) holding the row lock the whole time, on every request: a page
# whose pictures all count against the same address queued on that one row. Counts are still shared by every process and survive restarts.
#
# A row whose window has ended starts again from the next count, and finished rows are deleted now and then (one statement, about once every
# PURGE_EVERY counts). Keys hold an IP address or a user id, as they did in Solid Cache, and are passed as bind values so they are never part of
# the SQL text.
class PostgresCounterStore
  PURGE_EVERY = 500

  INCREMENT_SQL = <<~SQL.squish.freeze
    INSERT INTO throttle_counters (key, count, expires_at) VALUES ($1, $2, statement_timestamp() + make_interval(secs => $3))
    ON CONFLICT (key) DO UPDATE SET
      count = CASE WHEN throttle_counters.expires_at > statement_timestamp() THEN throttle_counters.count + EXCLUDED.count ELSE EXCLUDED.count END,
      expires_at = CASE WHEN throttle_counters.expires_at > statement_timestamp() THEN throttle_counters.expires_at ELSE EXCLUDED.expires_at END
    RETURNING count
  SQL
  WRITE_SQL = <<~SQL.squish.freeze
    INSERT INTO throttle_counters (key, count, expires_at) VALUES ($1, $2, statement_timestamp() + make_interval(secs => $3))
    ON CONFLICT (key) DO UPDATE SET count = EXCLUDED.count, expires_at = EXCLUDED.expires_at
  SQL
  READ_SQL = "SELECT count FROM throttle_counters WHERE key = $1 AND expires_at > statement_timestamp()".freeze
  DELETE_SQL = "DELETE FROM throttle_counters WHERE key = $1".freeze
  PURGE_SQL = "DELETE FROM throttle_counters WHERE expires_at < statement_timestamp() - interval '1 minute'".freeze
  # Rack::Attack asks for a few seconds past the end of the window; without an expiry a count lasts a day.
  DEFAULT_SECONDS = 1.day.to_i

  def initialize(random: Random.new)
    @random = random
  end

  # The count after adding `amount` (Rack::Attack calls it with 1 and the seconds left in the window).
  def increment(key, amount = 1, expires_in: nil, **)
    count = value(INCREMENT_SQL, "Throttle count", [ key.to_s, amount.to_i, seconds(expires_in) ])
    purge if @random.rand(PURGE_EVERY).zero?
    count.to_i
  end

  def read(key, **)
    value(READ_SQL, "Throttle read", [ key.to_s ])&.to_i
  end

  def write(key, value, expires_in: nil, **)
    with_connection { |connection| connection.exec_update(WRITE_SQL, "Throttle write", [ key.to_s, value.to_i, seconds(expires_in) ]) }
    true
  end

  def delete(key, **)
    with_connection { |connection| connection.exec_delete(DELETE_SQL, "Throttle delete", [ key.to_s ]) }.positive?
  end

  # Every counter (tests, and an operator who wants to lift every limit at once).
  def clear(**)
    with_connection { |connection| connection.exec_delete("DELETE FROM throttle_counters", "Throttle clear") }
    true
  end

  private

  # Housekeeping after the count has been made. It must never raise out of increment: FailOpenCacheStore would answer nil and Rack::Attack would
  # then write the counter back to 1, a fresh allowance for a bucket near its limit. Logged by class name only.
  def purge
    delete_finished
  rescue StandardError => error
    Rails.logger.warn("Rack::Attack counter purge failed (#{error.class})")
    nil
  end

  def delete_finished = with_connection { |connection| connection.exec_delete(PURGE_SQL, "Throttle purge") }

  # exec_query, not select_value: the query cache would answer a second count of the same key in one request with the first result.
  def value(sql, name, binds) = with_connection { |connection| connection.exec_query(sql, name, binds).rows.first&.first }

  def seconds(expires_in) = (expires_in || DEFAULT_SECONDS).to_f

  def with_connection(&) = ActiveRecord::Base.with_connection(&)
end
