# How one cell of an Analytics::Report table is shown on /admin/analytics. Every status is words on a pill, never colour alone.
module AdminAnalyticsHelper
  STATUS_BADGES = { "ok" => "success", "stale" => "destructive", "failed" => "destructive", "never_run" => "destructive",
                    "drop_1" => "destructive", "drop_2" => "destructive", "drop_3" => "destructive", "running" => "muted", "off" => "muted", "unscheduled" => "muted" }.freeze

  def analytics_cell(column, value)
    return "-" if value.nil? || value == ""
    return value if value.is_a?(String) && value == Analytics::Report::SUPPRESSED

    case column.kind
    when :count then number_with_delimiter(value)
    when :percent then "#{number_with_precision(value, precision: 1)}%"
    when :percent_bar
      safe_join([ "#{number_with_precision(value, precision: 1)}%", tag.progress(class: "progress admin-metrics__inline-bar", data: { variant: "admin" }, max: 100, value: value.to_f.clamp(0, 100), "aria-hidden": "true") ])
    when :hours then number_with_precision(value, precision: 1, delimiter: ",")
    when :bytes then number_to_human_size(value)
    when :time then tag.time(Time.iso8601(value).strftime("%-d %b %H:%M"), datetime: value, title: "UTC")
    when :status then admin_badge(Analytics::Report::Sections::STATUS_TEXT.fetch(value, value.humanize), STATUS_BADGES.fetch(value, "muted"))
    else value
    end
  end

  def analytics_range_label(key) = key == "all" ? "All time" : "Last #{key} days"

  def analytics_download_path(table, range, format) = admin_analytics_path(format: format, report: table.key, range: range)
end
