# Pieces shared by the three boss pages under /admin/bosses (the chain, the pictures, the names).
module AdminBossesHelper
  # The tab bar the three pages share. Plain links, the current one marked with aria-current (and with its fill), counts in the labels.
  def admin_boss_tabs(current)
    tabs = [
      [ :chain, "Chain", admin_bosses_path ],
      [ :pictures, "Pictures (#{BossImage.count})", admin_boss_images_path ],
      [ :names, "Names (#{BossName.count})", admin_boss_names_path ]
    ]
    tag.nav(class: "admin-boss-tabs", "aria-label": "Boss chain pages") do
      safe_join(tabs.map do |key, label, path|
        link_to label, path, class: "btn", "data-variant": (key == current ? "primary" : "cream"), "data-size": "sm", "aria-current": (key == current ? "page" : nil)
      end)
    end
  end

  # HP an hour for text: "10" or "13.5".
  def boss_rate_text(milli) = BossSetting.format_rate(milli)

  # A run of hours as "52.5 hours", never more than one decimal.
  def boss_hours_text(hours) = "#{number_with_precision(hours, precision: 1, strip_insignificant_zeros: true, delimiter: ',')} #{hours.round(1) == 1 ? 'hour' : 'hours'}"

  # How long a boss lasted, in the units a person would say it: "2 days 15 hours 30 minutes", "40 minutes". Whole minutes, rounded down.
  def boss_duration_text(from, to)
    minutes = [ ((to - from) / 60).floor, 0 ].max
    days, rest = minutes.divmod(1440)
    hours, mins = rest.divmod(60)
    parts = [ [ days, "day" ], [ hours, "hour" ], [ mins, "minute" ] ].filter_map { |count, unit| "#{count} #{unit.pluralize(count)}" if count.positive? }
    parts.empty? ? "under a minute" : parts.join(" ")
  end
end
