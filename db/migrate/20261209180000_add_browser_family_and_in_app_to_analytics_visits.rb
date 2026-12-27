# Two coarse columns on a visit, read from the user agent when the visit starts and the string thrown away: the browser family and whether the page
# opened inside another app's browser (Slack, Discord, Instagram, ...). They tell real browsers from link scanners and in-app views in the funnel.
#
# Expand-only: two nullable columns (NULL for visits from before). Old pods ignore them.
class AddBrowserFamilyAndInAppToAnalyticsVisits < ActiveRecord::Migration[8.1]
  def change
    add_column :analytics_visits, :browser_family, :string, limit: 8
    add_column :analytics_visits, :in_app, :string, limit: 12
    add_check_constraint :analytics_visits, "browser_family IN ('chrome', 'safari', 'firefox', 'edge', 'other')", name: "analytics_visits_browser_family_check"
    add_check_constraint :analytics_visits, "in_app IN ('slack', 'discord', 'instagram', 'other_inapp', 'none')", name: "analytics_visits_in_app_check"
  end
end
