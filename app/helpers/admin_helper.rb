# Small markup helpers for the admin pages (app/views/admin), so every table and status looks the same.
module AdminHelper
  # The admin pages, in one list the nav above every admin page reads (layouts/_admin_nav): the ones staff use every day sit in the bar, the rest
  # (setting up the game, the systems) under "More". A page behind a feature flag is listed only while the flag is on.
  def admin_pages
    [ { label: "Dashboard", path: admin_root_path },
      { label: "Ships", path: admin_ships_path },
      { label: "Orders", path: admin_orders_path },
      ({ label: "Merch", path: admin_merch_claims_path } if feature?(:merch_track)),
      { label: "Projects", path: admin_projects_path },
      { label: "People", path: admin_users_path },
      { label: "Analytics", path: admin_analytics_path },
      { label: "Audit", path: admin_audit_path } ].compact
  end

  def admin_more_pages
    [ { label: "Shop items", path: admin_shop_items_path },
      { label: "Boss chain", path: admin_bosses_path },
      { label: "Quests", path: admin_quests_path },
      { label: "Messages", path: admin_messages_path },
      { label: "Short links", path: admin_short_links_path },
      { label: "Claude tokens", path: admin_tokens_path },
      ({ label: "Teams", path: admin_teams_path } if feature?(:team)),
      ({ label: "Plinko", path: admin_plinko_path } if feature?(:plinko)),
      ({ label: "NPS survey", path: admin_nps_path } if feature?(:nps)),
      ({ label: "Email", path: admin_email_path } if feature?(:email)),
      { label: "Image storage", path: admin_r2_path },
      { label: "Unified push", path: admin_unified_path },
      { label: "Ship event", path: admin_ship_event_path },
      *YswsImport::Program.every.map { |program| { label: program.ysws_name, path: public_send("admin_#{program.key}_imports_path") } },
      { label: "Feature flags", path: flipper_ui_path, external: true } ].compact
  end

  # Whether a nav link is the page the staff member is on: the dashboard only exactly, any other page also for the pages under it.
  def admin_page_current?(path)
    request.path == path || (path != admin_root_path && request.path.start_with?("#{path}/"))
  end

  # "+3 (+33%)" for `now` against `before`; "same" when equal; nil when there is nothing to compare with.
  def admin_change(now, before)
    return unless before&.positive?

    diff = now - before
    return "same as" if diff.zero?

    format("%<sign>s%<diff>s (%<sign>s%<percent>d%%) vs", sign: diff.positive? ? "+" : "-", diff: number_with_precision(diff.abs, precision: 1, strip_insignificant_zeros: true), percent: (diff.abs * 100.0 / before).round)
  end

  # Time as hours with one decimal: "12.5 h".
  def admin_hours(seconds) = "#{number_with_precision(seconds / 3600.0, precision: 1, delimiter: ',', strip_insignificant_zeros: true)} h"

  # What a staff member typed into one form that the server refused (@typed = { form:, values: }), so the page comes back with it instead of blank.
  # Only the form that was submitted gets its values back: the order page has several forms with a field of the same name.
  def typed_value(form, key, fallback = nil)
    return fallback unless @typed && @typed[:form] == form

    @typed[:values].fetch(key, fallback)
  end

  # The merch-claim queue's three statuses (orders have six: OrderStatusHelper::ORDER_STATUS_BADGES).
  ORDER_BADGES = { "requested" => "warning", "fulfilled" => "success", "cancelled" => "muted" }.freeze

  # Who did an audited change when the row has no staff member: "System" for a change the app made itself (AdminAudit.record_system!, metadata
  # `by: "system"`: simulated time taken off an account that is no longer staff), else "Former staff member" (the actor was deleted).
  def admin_audit_missing_actor(event) = event.metadata.is_a?(Hash) && event.metadata["by"] == "system" ? "System" : "Former staff member"

  # A table that scrolls sideways inside its own box on a phone instead of the page. The wrapper is focusable and named so
  # keyboard users can scroll it (axe: scrollable-region-focusable).
  def table_region(label, &block)
    tag.div(class: "table-container", tabindex: 0, role: "region", "aria-label": label, &block)
  end

  # A status shown as words on a coloured pill, never colour alone.
  def admin_badge(text, variant = nil)
    tag.span(text, class: "badge", data: { variant: variant || "plain" })
  end

  def admin_ship_badge(ship)
    return admin_badge("Waiting", "warning") if ship.status_submitted?

    admin_badge(ship.status.humanize, ShipsHelper::STATUS_BADGES.fetch(ship.status))
  end

  # Staff see the real status, a hold included (the buyer's page and list never do).
  def admin_order_badge(order, _text = nil)
    tag.span(staff_order_status_text(order), class: class_names("badge shop-status", "shop-status--#{order.status}"), data: { variant: OrderStatusHelper::ORDER_STATUS_BADGES.fetch(order.status) })
  end

  # How long something has waited, short: "40 min", "5 h", "3 days" (Save Point's review wait readout).
  def admin_wait_text(since, now: Time.current)
    seconds = [ (now - since).to_i, 0 ].max
    return "#{[ seconds / 60, 1 ].max} min" if seconds < 1.hour
    return "#{seconds / 1.hour} h" if seconds < 2.days

    "#{seconds / 1.day} days"
  end

  # A waiting ship's age as words on a pill: muted under a day, a warning from a day, danger from three days (Admin::ShipsController).
  def admin_wait_badge(ship, now: Time.current)
    age = now - ship.submitted_at
    variant = if age >= Admin::ShipsController::VERY_LATE then "destructive" elsif age >= Admin::ShipsController::LATE then "warning" else "muted" end
    admin_badge("Waiting #{admin_wait_text(ship.submitted_at, now: now)}", variant)
  end

  # "Being reviewed by Sam" while someone else holds the waiting ship, "You are reviewing it" for the holder; nothing otherwise (Ships::Claim).
  def admin_claim_badge(ship, viewer, now: Time.current)
    return unless Ships::Claim.live?(ship, now: now)
    return admin_badge("You are reviewing it", "success") if ship.claimed_by_id == viewer.id

    admin_badge("Being reviewed by #{ship.claimed_by&.display_name.presence || 'another reviewer'}", "info")
  end

  REVIEW_BADGES = { "unreviewed" => [ "Not marked", "muted" ], "ok" => [ "Reviewed OK", "success" ],
                    "flagged" => [ "Flagged", "destructive" ] }.freeze

  # A project's review state as words on a pill (never colour alone).
  def admin_review_badge(project)
    text, variant = REVIEW_BADGES.fetch(project.review_status)
    admin_badge(text, variant)
  end

  # A link out to something a teen typed (their repo or demo). Plain text link, https only, never embedded; nil for anything
  # else (a javascript: or http: value, though the database already refuses those).
  def admin_external_link(url)
    return unless url.to_s.match?(%r{\Ahttps://[^\s]+\z})

    link_to url.to_s.delete_prefix("https://"), url.to_s, rel: "noopener noreferrer nofollow", target: "_blank"
  end

  # The owner's display name only (never email or ids), linked to the staff user page when that page exists.
  def admin_owner_name(user)
    name = user.display_name.presence || "No name"
    respond_to?(:admin_user_path) ? link_to(name, admin_user_path(user)) : name
  end

  SHIP_COUNT_LABELS = { "submitted" => "waiting", "approved" => "approved", "rejected" => "rejected", "changes_needed" => "changes needed", "withdrawn" => "withdrawn" }.freeze

  # "2 ships (1 waiting, 1 approved)" from { "submitted" => 1, "approved" => 1 }; "None" when empty.
  def admin_ship_counts_text(counts)
    return "None" if counts.blank?

    parts = SHIP_COUNT_LABELS.filter_map { |status, label| "#{counts[status]} #{label}" if counts[status].to_i.positive? }
    "#{pluralize(counts.values.sum, 'ship')} (#{parts.join(', ')})"
  end

  # The queue's own URL with some filters changed; only the whitelisted filters ever reach a link.
  def admin_projects_filter_path(filters, **changes)
    admin_projects_path(filters.merge(changes).compact_blank)
  end

  # "5 hours" for a price in coins (10 coins is an hour of approved coding, from config/game.yml).
  def shop_hours_text(coins) = Prize.hours_text_for(coins.to_i)

  # The question asked before archiving an item; says how many people have it picked.
  def shop_archive_confirm(name, picks)
    sentence = "Archive #{name}? It will disappear from the shop, the landing page and the prize picker."
    sentence += " #{picks} #{picks == 1 ? 'person is' : 'people are'} working toward it: their pick and any orders already made keep working." if picks.positive?
    sentence
  end

  # A median from OnboardingFunnel::Median: "3 hours", "2 days", or "No one yet" when nobody got there.
  # The funnel river's column heads: the step's full label is too long for a column, and is kept as the head's title.
  FUNNEL_SHORT_LABELS = {
    visited: "Visited", age: "Started", prize: "Prize", project: "Built before", schedule: "Schedule", signup: "Sign-up page",
    signed_up: "Signed up", onboarded: "Onboarded", hackatime: "Hackatime", coded: "Coded a day", shipped: "Shipped",
    approved: "Approved", purchased: "Purchased"
  }.freeze

  def funnel_short_label(key) = FUNNEL_SHORT_LABELS.fetch(key.to_sym) { key.to_s.humanize }

  def funnel_duration(median)
    return "No one yet" if median.value.nil?
    return pluralize(tidy_number(median.value), "day") if median.unit == :days

    seconds = median.value
    return pluralize(tidy_number(seconds / 86_400.0), "day") if seconds >= 86_400
    return pluralize(tidy_number(seconds / 3600.0), "hour") if seconds >= 3600

    pluralize((seconds / 60.0).round, "minute")
  end

  def tidy_number(value)
    rounded = value.round(1)
    rounded == rounded.to_i ? rounded.to_i : rounded
  end

  # A moment as staff read it: "Sun 20 Dec 2026, 7:00 AM EST" (the staff zone, AdminClock), with the UTC time beside it for checking against the data.
  def admin_event_time(instant)
    local = instant.in_time_zone(AdminClock.zone)
    "#{local.strftime("%a %-d %b %Y, %-I:%M %p %Z")} (#{instant.utc.strftime("%H:%M")} UTC)"
  end
end
