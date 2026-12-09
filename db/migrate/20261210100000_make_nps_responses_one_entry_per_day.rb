# The survey becomes one entry per person per local day (the /feedback page, flag `nps`): a later answer the same day is merged into that
# day's entry instead of being a second row, and an entry may be feedback only, with no score.
#
# - `score` may be NULL (written feedback without the 1 to 10 question). A score that is there is still 0 to 10.
# - `answered_on`: the person's local date of the answer (Hours::Days.local_date of answered_at in users.time_zone). The unique key is now
#   (user_id, answered_on). Existing rows are backfilled from answered_at in the person's current zone; they were one per 3-day prompt window,
#   so no two can share a day, and this migration raises if it finds any rather than guess which to keep.
# - `prompt_window_date` stays (Nps::Submit still checks the Orpheus window against it) but is no longer unique: a feedback-only entry stores
#   its local date there, and a later scored answer to an older window can land on another day.
# - `doing_well` and `improve` hold every answer of the day, joined: at most 2000 characters each (one answer is still at most 300).
# - `source` gains `link` (the /feedback page).
class MakeNpsResponsesOneEntryPerDay < ActiveRecord::Migration[8.1]
  BATCH = 1_000

  def up
    add_column :nps_responses, :answered_on, :date
    backfill_answered_on
    duplicates = select_value("SELECT COUNT(*) FROM (SELECT 1 FROM nps_responses GROUP BY user_id, answered_on HAVING COUNT(*) > 1) AS days").to_i
    raise "#{duplicates} person-days have more than one survey answer; merge them by hand before this migration" if duplicates.positive?

    change_column_null :nps_responses, :answered_on, false
    add_index :nps_responses, %i[user_id answered_on], unique: true
    remove_index :nps_responses, %i[user_id prompt_window_date], unique: true
    add_index :nps_responses, %i[user_id prompt_window_date]

    change_column_null :nps_responses, :score, true
    remove_check_constraint :nps_responses, name: "nps_responses_score_check"
    add_check_constraint :nps_responses, "score IS NULL OR (score >= 0 AND score <= 10)", name: "nps_responses_score_check"

    %i[doing_well improve].each do |column|
      remove_check_constraint :nps_responses, name: "nps_responses_#{column}_length_check"
      change_column :nps_responses, column, :string, limit: 2000
      add_check_constraint :nps_responses, "#{column} IS NULL OR char_length(#{column}) <= 2000", name: "nps_responses_#{column}_length_check"
    end

    remove_check_constraint :nps_responses, name: "nps_responses_source_check"
    add_check_constraint :nps_responses, "source IN ('slack_dm', 'orpheus', 'strip', 'link')", name: "nps_responses_source_check"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "entries without a score and merged text longer than 300 characters have nowhere to go"
  end

  private

  # In Ruby, with the same zone rule as Hours::Days (an ActiveSupport zone name or an IANA id; blank or unknown is UTC). The table is small.
  def backfill_answered_on
    rows = select_rows(<<~SQL.squish)
      SELECT nps_responses.id, nps_responses.answered_at, users.time_zone
      FROM nps_responses JOIN users ON users.id = nps_responses.user_id
    SQL
    utc = Time.find_zone!("UTC")
    dates = rows.map do |id, answered_at, zone_name|
      zone = (zone_name.present? && Time.find_zone(zone_name)) || utc
      instant = answered_at.is_a?(Time) ? answered_at : utc.parse(answered_at.to_s)
      [ id, instant.in_time_zone(zone).to_date ]
    end
    dates.each_slice(BATCH) do |slice|
      values = slice.map { |id, date| "(#{Integer(id)}, #{quote(date.iso8601)}::date)" }.join(", ")
      exec_update("UPDATE nps_responses SET answered_on = days.answered_on FROM (VALUES #{values}) AS days(id, answered_on) WHERE nps_responses.id = days.id")
    end
  end
end
