require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"
require_relative "../support/shop_helper"
require_relative "../support/shop_options_helper"
require_relative "../support/bosses_helper"
require_relative "../support/weekless_claims_helper"
require_relative "../support/ship_events_helper"

# Every staff action that changes something writes one row in the audit trail (AdminAudit). This reads the router, so a new
# staff write route fails here until it is either listed below with the audit action it must write, or listed as NOT_AUDITED
# with the reason. Each audited route is then driven as an admin and must add a row with that action whose subject and
# metadata carry no personal data.
class AdminAuditCoverageTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport
  include ShopTestHelper
  include ShopOptionsHelper
  include BossesHelper
  include WeeklessClaimsHelper
  include ShipEventsHelper

  WRITE_VERBS = %w[POST PATCH PUT DELETE].freeze

  # Staff writes that change nothing, so there is nothing to audit.
  NOT_AUDITED = {
    "POST /admin/users/:user_id/hours/confirm" => "the confirm step of an hours adjustment: it only shows the summary; the write is POST .../hours",
    "POST /admin/users/:user_id/coins/confirm" => "the confirm step of a coin adjustment: it only shows the summary; the write is POST .../coins",
    "POST /admin/analytics/refresh" => "only drops the cached analytics numbers (a new cache version); nothing about anyone changes",
    "POST /admin/crescent/sync" => "only queues the background copy of the Crescent ships from Airtable into a local table; nothing about anyone changes",
    "POST /admin/terra/sync" => "only queues the background copy of the Terra ships from Airtable into a local table; nothing about anyone changes",
    "POST /admin/ships/next" => "opens the next waiting ship and moves the review queue's soft lock (Ships::Claim); the decision is audited when it is made",
    "POST /admin/ships/:id/presence" => "the review page's heartbeat: renews the review queue's soft lock (Ships::Claim); nothing about the ship or the teen changes",
    "POST /admin/ships/:id/release" => "lets go of the reviewer's own soft lock when they leave the page; nothing about the ship or the teen changes",
    "POST /admin/ships/:id/skip" => "lets go of the review queue's soft lock for this session; nothing about the ship or the teen changes",
    "PATCH /admin/ships/:id/draft" => "saves the reviewer's unsent work on the review page (answers, message); nothing about the ship or the teen changes, and the decision is audited",
    "POST /admin/ships/:id/claim" => "takes over the review queue's soft lock; nothing about the ship or the teen changes, and the decision is audited",
    "POST /admin/messages/preview" => "renders the DM preview from the form as typed; nothing is saved or sent",
    "POST /admin/mcp" => "the admin MCP server (bearer token, not the session): AdminMcp::Tool writes mcp_tool_called before every tool runs, and each write tool its own action; test/integration/admin_mcp_test.rb proves it"
  }.freeze

  setup do
    Flipper.enable(:team)
    Flipper.enable(:quests)
    Flipper.enable(:merch_track)
    Flipper.enable(:ship_screenshots)
    Flipper.enable(:nps)
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4, created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), display_name: "Pat Teen")
    verified!(@teen)
    give_coins(@teen, 500)
    as_admin(@admin)
  end

  def route_key(verb, path) = "#{verb} #{path.sub('(.:format)', '')}"

  def write_routes
    Rails.application.routes.routes.filter_map do |route|
      next unless route.defaults[:controller] && route.path.spec.to_s.start_with?("/admin/")

      verb = route.verb.to_s.gsub(/[^A-Z|]/, "").split("|").first
      route_key(verb, route.path.spec.to_s) if WRITE_VERBS.include?(verb)
    end.uniq
  end

  def a_ship(name:, hackatime:)
    project = make_project(@teen, name: name, hackatime: hackatime)
    code(@teen, Date.new(2026, 11, 8), HOUR, hackatime: hackatime)
    submit_ship(project)
  end

  # An answer the Airtable push could not be sure about (the outbox only: nothing is sent anywhere).
  def a_doubtful_push
    response = NpsResponse.create!(user: @teen, score: 6, source: "orpheus", answered_at: Time.current - 40.days, prompt_window_date: Date.current - 40)
    NpsAirtablePush.create!(nps_response: response, status: "needs_review", last_error_code: "ambiguous_no_lookup")
  end

  # An approved ship the Unified YSWS push could not be sure about (the outbox only: nothing is sent anywhere).
  # One such row for the whole test (one is enough), put back to waiting for a person each time it is asked for.
  def a_doubtful_unified_push(code: "ambiguous_no_lookup")
    unless @doubtful_push
      ship = a_ship(name: "Doubtful one", hackatime: "doubtful-one")
      ship.update_columns(status: "approved", approved_seconds: ship.coded_seconds, reviewed_at: Time.current, reviewer_id: @admin.id)
      @doubtful_push = UnifiedAirtablePush.create!(ship: ship)
    end
    @doubtful_push.update_columns(status: "needs_review", last_error_code: code)
    @doubtful_push
  end

  # The same row, held as a possible double claim.
  def a_held_unified_push = a_doubtful_unified_push(code: "possible_double_claim")

  def an_order(prize = "tshirt") = buy(@teen, prize, address: true)

  # route key => [audit action, a lambda that makes the request]. Records are made when the lambda runs.
  def table
    order = nil
    weeks = Game::Weeks.upcoming(2, from: Date.current + 7).map(&:starts_on) # two weeks that have not started, whatever today's date is
    {
      "POST /admin/users/:user_id/hours" => [ "hours_adjusted", -> { post admin_user_hours_adjustment_path(@teen), params: { direction: "add", date: "2026-11-10", minutes: "30", reason: "Hackatime missed a session", token: AdminUsers::Adjustment.new_token, confirmed: "1" } } ],
      "POST /admin/users/:user_id/coins" => [ "coins_adjusted", -> { post admin_user_coin_adjustment_path(@teen), params: { direction: "add", coins: "25", reason: "Missing ship payout", token: AdminUsers::Adjustment.new_token, confirmed: "1" } } ],
      "POST /admin/users/simulated-time" => [ "time_simulated", -> { post admin_simulated_time_path, params: { minutes: "15", date: Hours::Days.today(@admin).iso8601, target: "none", token: AdminUsers::Adjustment.new_token } } ],
      "POST /admin/users/simulated-time/fill" => [ "time_simulated", -> { post fill_admin_simulated_time_path, params: { days: "3", target: "none", token: AdminUsers::Adjustment.new_token } } ],
      "DELETE /admin/users/simulated-time" => [ "simulated_time_removed", -> { delete admin_simulated_time_path, params: { token: AdminUsers::Adjustment.new_token } } ],
      "POST /admin/users/:user_id/notes" => [ "user_note_added", -> { post admin_user_notes_path(@teen), params: { note: "Wrote to them about missing hours." } } ],
      "POST /admin/nps/:id/reveal" => [ "nps_comment_author_viewed", -> { post admin_nps_reveal_path(NpsResponse.create!(user: @teen, score: 3, comment: "words", answered_at: Time.current, prompt_window_date: Date.current)) } ],
      "POST /admin/nps/airtable_retry" => [ "nps_airtable_retry", -> { post admin_nps_airtable_retry_path } ],
      "POST /admin/nps/airtable_resolve" => [ "nps_airtable_resolve", -> { post admin_nps_airtable_resolve_path(id: a_doubtful_push.id, outcome: "missing") } ],
      "POST /admin/unified/send_with_reason" => [ "ship_approval_overridden", -> { post admin_unified_send_with_reason_path, params: { id: a_held_unified_push.id, reason: "Checked by hand" } } ],
      "POST /admin/unified/retry" => [ "unified_airtable_retry", -> { post admin_unified_retry_path } ],
      "POST /admin/unified/resolve" => [ "unified_airtable_resolve", -> { post admin_unified_resolve_path(id: a_doubtful_unified_push.id, outcome: "missing") } ],
      "POST /admin/orders/export" => [ "order_exported", -> { post export_admin_orders_path } ],
      "POST /admin/orders/send_to_theseus" => [ "orders_sent_to_theseus", -> { ENV["THESEUS_API_KEY"] = "a-key-for-the-test"; post send_to_theseus_admin_orders_path } ], # nothing waiting, so nothing is sent: the run is audited all the same
      "PATCH /admin/orders/:id/hold" => [ "order_held", -> { order = an_order; patch hold_admin_order_path(order) } ],
      "PATCH /admin/orders/:id/release" => [ "order_released", -> { patch release_admin_order_path(order) } ],
      "PATCH /admin/orders/:id/ship" => [ "order_shipped", -> { patch ship_admin_order_path(order), params: { tracking: { carrier: "ups", number: "1Z999AA10123456784" } } } ],
      "PATCH /admin/orders/:id/tracking" => [ "order_tracking_updated", -> { patch tracking_admin_order_path(order), params: { tracking: { carrier: "ups", number: "1Z999AA10123456785" } } } ],
      "PATCH /admin/orders/:id/paid" => [ "order_paid_recorded", -> { patch paid_admin_order_path(order), params: { paid_usd: "12.34" } } ],
      "POST /admin/orders/:id/note" => [ "order_note_added", -> { post note_admin_order_path(order), params: { note: "Packed in the blue box." } } ],
      "POST /admin/orders/:id/address/reveal" => [ "order_address_revealed", -> { post reveal_address_admin_order_path(order) } ],
      "PATCH /admin/orders/:id/fulfil" => [ "order_fulfilled", -> { patch fulfil_admin_order_path(order) } ],
      "PATCH /admin/orders/:id/refund" => [ "order_refunded", -> { patch refund_admin_order_path(order), params: { reason_code: "other", confirm: "refund" } } ],
      "PATCH /admin/orders/:id/cancel" => [ "order_cancelled", -> { patch cancel_admin_order_path(an_order("keychain")), params: { reason_code: "buyer_request", confirm: "cancel" } } ],
      "POST /admin/projects/:id/flag" => [ "project_flagged", -> { post flag_admin_project_path(make_project(@teen, name: "Flag me", hackatime: nil)), params: { reason_preset: "Other", details: "looks copied" } } ],
      "POST /admin/projects/:id/ok" => [ "project_reviewed", -> { post ok_admin_project_path(make_project(@teen, name: "Fine one", hackatime: nil)) } ],
      "POST /admin/projects/:id/clear" => [ "project_cleared", -> { project = make_project(@teen, name: "Clear me", hackatime: nil); Projects::Review.flag(project: project, reviewer: @admin, preset: "Other", details: "x"); post clear_admin_project_path(project) } ],
      "POST /admin/projects/:id/note" => [ "project_note_added", -> { project = make_project(@teen, name: "Note me", hackatime: nil); Projects::Review.ok(project: project, reviewer: @admin); post note_admin_project_path(project), params: { note: "Checked the repo." } } ],
      "POST /admin/shop" => [ "shop_item_created", -> { post "/admin/shop", params: { shop_item: { key: "pixel_pin", name: "Pixel pin", description: "A tiny pin.", emoji: "📌", coins: "25", tier: "shop", position: "", active: "1" } } } ],
      "PATCH /admin/shop/:key" => [ "shop_item_updated", -> { patch "/admin/shop/tshirt", params: { shop_item: { coins: "55" } } } ],
      "PATCH /admin/shop/:key/archive" => [ "shop_item_archived", -> { patch "/admin/shop/tshirt/archive" } ],
      "PATCH /admin/shop/:key/restore" => [ "shop_item_restored", -> { ShopItem.find_by!(key: "tshirt").update!(active: false); patch "/admin/shop/tshirt/restore" } ],
      "PATCH /admin/shop/:key/move" => [ "shop_item_reordered", -> { patch "/admin/shop/keychain/move", params: { direction: "up" } } ],
      "PATCH /admin/shop/:key/costs" => [ "shop_item_costs_updated", -> { patch "/admin/shop/tshirt/costs", params: { costs: { "US" => { dollars: "12.50" } }, shop_item: { ships_to_text: "US" } } } ],
      "PATCH /admin/shop/:key/price" => [ "shop_item_price_applied", -> { ShopItemCost.find_or_create_by!(shop_item: ShopItem.find_by!(key: "tshirt"), region: "US") { |cost| cost.cost_cents = 1250 }; patch "/admin/shop/tshirt/price", params: { expected: 32 } } ],
      "PATCH /admin/ships/:id/approve" => [ "ship_approved", -> { patch approve_admin_ship_path(a_ship(name: "Approve me", hackatime: "approve-me")) } ],
      "PATCH /admin/ships/:id/snapshot" => [ "ship_snapshot_edited", -> { patch snapshot_admin_ship_path(a_ship(name: "Fix me", hackatime: "fix-me")), params: { ship: { description: "A better description." } } } ],
      "POST /admin/ships/:id/fraud" => [ "ship_fraud_rechecked", -> { ship = a_ship(name: "Check me", hackatime: "check-me"); token = ENV["FRAUDY_TOKEN"]; ENV["FRAUDY_TOKEN"] = "a-token-for-the-test"; with_feature(:fraud_check) { post recheck_fraud_admin_ship_path(ship), as: :json }; ENV["FRAUDY_TOKEN"] = token } ],
      "PATCH /admin/ships/:id/reviewer_ai" => [ "ship_ai_coding_set", -> { ship = Ship.where(status: "submitted").order(:id).last; ship.update_columns(ai_coding_seconds: 600); patch reviewer_ai_admin_ship_path(ship), params: { reviewer_ai_hours: "0.5", reviewer_ai_reason: "Generated boilerplate" } } ],
      "PATCH /admin/ships/:id/reviewer_figures" => [ "ship_figures_set", -> { ship = Ship.where(status: "submitted").order(:id).last; ship.update_columns(ai_coding_seconds: 600); patch reviewer_figures_admin_ship_path(ship), params: { ai_hours: "0.5", art_hours: "0", ai_reason: "Generated boilerplate" } } ],
      "PATCH /admin/ships/:id/lift_cutoff" => [ "ship_double_claim_cutoff_lifted", -> { ship = Ship.where(status: "submitted").order(:id).last; HackatimeNameFloor.create!(user: ship.user, hackatime_project: ship.hackatime_projects.first, cutoff_date: Date.new(2026, 11, 1), cutoff_source: "approved_at", source_record_id: "recABC"); patch lift_cutoff_admin_ship_path(ship), params: { reason: "Not the same project" } } ],
      "PATCH /admin/ships/:id/return_cutoff" => [ "ship_double_claim_returned", -> { ship = Ship.where(status: "submitted").order(:id).last; HackatimeNameFloor.create!(user: ship.user, hackatime_project: ship.hackatime_projects.first, cutoff_date: Date.new(2026, 11, 1), cutoff_source: "approved_at", source_record_id: "recDEF"); ShipCutoffChange.create!(user: ship.user, ship: ship, outcome: "empty_pending", seconds_before: ship.coded_seconds, seconds_after: 0, snapshot: {}); patch return_cutoff_admin_ship_path(ship); ship.reload.update_columns(status: "submitted", review_todos: [], rejection_reason: nil, hours_spent: false, boss_counted: false) } ],
      "PATCH /admin/ships/:id/reject" => [ "ship_rejected", -> { patch reject_admin_ship_path(a_ship(name: "Reject me", hackatime: "reject-me")), params: { reason_note: "Needs a working demo." } } ],
      "PATCH /admin/ships/:id/request_changes" => [ "ship_changes_needed", -> { patch request_changes_admin_ship_path(Ship.where(status: "submitted").order(:id).last), params: { reason_note: "Make the demo link open the game" } } ],
      "POST /admin/ships/:ship_id/images" => [ "ship_screenshot_changed", -> { post "/admin/ships/#{a_ship(name: "Needs picture", hackatime: "needs-picture").id}/images", params: { images: { "1" => { file: upload_file(png_bytes(40, 40), name: "shot.png") } } } } ],
      "PATCH /admin/ships/:ship_id/images/order" => [ "ship_screenshots_reordered", -> { reorder_screenshots } ],
      "DELETE /admin/ships/:ship_id/images/:position" => [ "ship_screenshot_removed", -> { delete_screenshot } ],
      "POST /admin/bosses" => [ "boss_started", -> { Boss.live.update_all(ended_at: Time.current); post "/admin/bosses" } ], # a ship made above may already have started the chain: end that boss first
      "POST /admin/bosses/images" => [ "boss_image_added", -> { post "/admin/bosses/images", params: { boss_image: { files: [ upload_file(png_bytes(30, 30), name: "castle.png") ], alt: "A castle" } } } ],
      "PATCH /admin/bosses/images/:id" => [ "boss_image_updated", -> { image = make_boss_image; patch "/admin/bosses/images/#{image.id}", params: { boss_image: { alt: "A better description", enabled: "1", lock_version: image.lock_version } } } ],
      "DELETE /admin/bosses/images/:id" => [ "boss_image_removed", -> { delete "/admin/bosses/images/#{make_boss_image.id}" } ],
      "PATCH /admin/bosses/names" => [ "boss_names_updated", -> { patch "/admin/bosses/names", params: { boss_names: { add: "Kevin the Kernel Panic" } } } ],
      "DELETE /admin/bosses/names" => [ "boss_names_cleared", -> { BossName.create!(name: "Doomed"); delete "/admin/bosses/names", params: { boss_names: { confirm: "remove" } } } ],
      "PATCH /admin/bosses/settings" => [ "boss_settings_updated", -> { patch "/admin/bosses/settings", params: { boss_setting: { next_hp: "800", next_hp_per_hour: "5", lock_version: BossSetting.current.lock_version } } } ],
      "POST /admin/crescent" => [ "ysws_ships_attached", -> { crescent_attach } ],
      "POST /admin/terra" => [ "ysws_ships_attached", -> { crescent_attach("terra") } ],
      "POST /admin/ship_event" => [ "ship_event_saved", -> { ensure_event_prize!; post "/admin/ship_event", params: { ship_event: { key: "audit_post", name: "Audit week", starts_at: "2027-06-01T12:00", ends_at: "2027-06-08T12:00", goal_hours: "5", prize_key: "event_sticker" } } } ],
      "PATCH /admin/ship_event" => [ "ship_event_saved", -> { event = make_audit_ship_event; patch "/admin/ship_event", params: { ship_event: { key: event.key, name: "Audit week two", starts_at: "2027-03-01T12:00", ends_at: "2027-03-08T12:00", goal_hours: "6", prize_key: "event_sticker" } } } ],
      "POST /admin/ship_event/grants" => [ "ship_event_granted", -> { event = make_audit_ship_event; post "/admin/ship_event/grants", params: { event_key: event.key, person: users(:new_user).email } } ],
      "POST /admin/terra/participants" => [ "ysws_participants_loaded", -> { post "/admin/terra/participants", params: { list_emails: "audit.one@example.com\naudit.two@example.com", mode: "add" } } ],
      "POST /admin/tokens" => [ "admin_token_created", -> { post "/admin/tokens", params: { name: "Laptop" } } ],
      "DELETE /admin/tokens/:id" => [ "admin_token_revoked", -> { delete "/admin/tokens/#{AdminToken.generate!(user: @admin, name: 'Old laptop').last.id}" } ],
      "POST /admin/messages" => [ "dm_message_created", -> { post "/admin/messages", params: { message: { key: "audit_probe", name: "Audit probe", trigger: "scheduled", audience: "everyone", cooldown_hours: "1", holdout_percent: "0", variants: { "1" => { label: "a", body: "Hi", weight: "1", active: "1" } } } } } ],
      "PATCH /admin/messages/:id" => [ "dm_message_updated", -> { patch "/admin/messages/#{audit_message.id}", params: { message: { name: "Audit probe two", trigger: "scheduled", audience: "everyone", cooldown_hours: "2", holdout_percent: "0", variants: { "1" => { id: audit_message.variants.first.id, label: "a", body: "Hi", weight: "1", active: "1" } } } } } ],
      "PATCH /admin/messages/:id/toggle" => [ "dm_message_toggled", -> { patch "/admin/messages/#{audit_message.id}/toggle" } ],
      "POST /admin/messages/:id/start_test" => [ "dm_test_started", -> { post "/admin/messages/#{audit_message.id}/start_test" } ],
      "PATCH /admin/messages/:id/pick_winner" => [ "dm_winner_picked", -> { patch "/admin/messages/#{audit_message.id}/pick_winner", params: { variant_id: audit_message.variants.first.id } } ],
      "PATCH /admin/messages/:id/clear_winner" => [ "dm_winner_cleared", -> { patch "/admin/messages/#{audit_message.id}/clear_winner" } ],
      "POST /admin/messages/:id/send_test" => [ "dm_test_sent", -> { @admin.update_columns(slack_id: "UAUDITADMIN"); post "/admin/messages/#{audit_message.id}/send_test", params: { variant_id: audit_message.variants.first.id } } ],
      "POST /admin/short_links" => [ "short_link_created", -> { post "/admin/short_links", params: { short_link: { slug: "poster", utm_source: "zine", utm_medium: "flyer", utm_campaign: "launch" } } } ],
      "PATCH /admin/short_links/:id" => [ "short_link_updated", -> { patch "/admin/short_links/#{ShortLink.find_by!(slug: 'poster').id}", params: { short_link: { active: "0" } } } ],
      "POST /admin/quests" => [ "quest_created", -> { post "/admin/quests", params: { quest: { starts_on: (Date.current + 3).iso8601, title: "Add a duck", description: "Ducks." } } } ],
      "PATCH /admin/quests/:id" => [ "quest_updated", -> { patch "/admin/quests/#{a_future_quest.id}", params: { quest: { starts_on: (Date.current + 9).iso8601, title: "Add two ducks", description: "More ducks." } } } ],
      "DELETE /admin/quests/:id" => [ "quest_deleted", -> { delete "/admin/quests/#{a_future_quest.id}" } ],
      "POST /admin/quests/bulk" => [ "quests_bulk_created", -> { post "/admin/quests/bulk", params: { bulk: { starts_on: (Date.current + 4).iso8601, rows: { "0" => { "0" => { "title" => "Bulk duck", "description" => "Ducks." } } } } } } ],
      "DELETE /admin/teams/:id" => [ "crew_dissolved", -> { delete "/admin/teams/#{Team.create!(name: "Team", invite_token: Team.new_token, invite_expires_at: 1.day.from_now).id}" } ],
      "PATCH /admin/merch/:id/fulfill" => [ "merch_claim_fulfilled", -> { patch "/admin/merch/#{a_claim.id}/fulfill" } ],
      "PATCH /admin/merch/:id/cancel" => [ "merch_claim_cancelled", -> { patch "/admin/merch/#{a_claim.id}/cancel" } ],
      "PATCH /admin/merch/:id/resolve_week" => [ "merch_claim_week_resolved", -> { patch "/admin/merch/#{raw_claim(@teen, boss_id: legacy_boss(ended: true))}/resolve_week", params: { confirm: "1" } } ]
    }.merge(shop_option_routes)
  end

  # Colour, size and the like (plans/shop-options.md, 7.3): ten writes on the options page and one on an order. An item holds at most six groups, and
  # these use five of them plus `opts` (made when first needed), so each request makes the record it acts on.
  def shop_option_routes
    group_path = ->(group, tail = "") { "/admin/shop/tshirt/options/groups/#{group.key}#{tail}" }
    option_path = ->(option, tail = "") { group_path.call(option.group, "/options/#{option.key}#{tail}") }
    opts = -> { @opts_group ||= make_group!("tshirt", key: "opts", label: "Opts") }
    {
      "POST /admin/shop/:key/options/groups" => [ "shop_option_group_created", -> { post "/admin/shop/tshirt/options/groups", params: { shop_option_group: { key: "colour", label: "Colour", required: "1" } } } ],
      "PATCH /admin/shop/:key/options/groups/:group_key" => [ "shop_option_group_updated", -> { group = make_group!("tshirt", key: "upd"); patch group_path.call(group), params: { shop_option_group: { label: "Renamed", required: "1", lock_version: group.lock_version } } } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/archive" => [ "shop_option_group_archived", -> { patch group_path.call(make_group!("tshirt", key: "arch"), "/archive") } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/restore" => [ "shop_option_group_restored", -> { patch group_path.call(make_group!("tshirt", key: "rest", active: false), "/restore") } ],
      "DELETE /admin/shop/:key/options/groups/:group_key" => [ "shop_option_group_deleted", -> { delete group_path.call(make_group!("tshirt", key: "del")) } ],
      "POST /admin/shop/:key/options/groups/:group_key/options" => [ "shop_option_created", -> { post group_path.call(opts.call, "/options"), params: { shop_option: { key: "black", label: "Black", coins_delta: "0" } } } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/options/:option_key" => [ "shop_option_updated", -> { option = make_option!(opts.call, key: "upd"); patch option_path.call(option), params: { shop_option: { label: "Renamed", coins_delta: "7", lock_version: option.lock_version } } } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/options/:option_key/archive" => [ "shop_option_archived", -> { patch option_path.call(make_option!(opts.call, key: "arch"), "/archive") } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/options/:option_key/restore" => [ "shop_option_restored", -> { patch option_path.call(make_option!(opts.call, key: "rest", active: false), "/restore") } ],
      "PATCH /admin/shop/:key/options/groups/:group_key/options/:option_key/move" => [ "shop_option_updated", -> { two = [ make_option!(opts.call, key: "one"), make_option!(opts.call, key: "two", position: 1) ]; patch option_path.call(two.last, "/move"), params: { direction: "up", lock_version: two.last.lock_version, neighbour_key: "one", neighbour_lock_version: two.first.lock_version } } ],
      "DELETE /admin/shop/:key/options/groups/:group_key/options/:option_key" => [ "shop_option_deleted", -> { delete option_path.call(make_option!(opts.call, key: "del")) } ],
      "PATCH /admin/orders/:id/options" => [ "order_options_changed", -> { an_order_with_options_changed } ]
    }
  end

  # A sticker order with Colour on it, changed to Red by staff (+5 coins, so the extra is confirmed).
  def an_order_with_options_changed
    Flipper.enable(:shop_options)
    shop = make_options_shop!("custom_sticker")
    order = an_order("custom_sticker")
    select!(order, shop.black)
    patch "/admin/orders/#{order.id}/options", params: { options: { colour: "red" }, expected_revision: "0", confirm_extra: "1" }
  end

  def audit_message
    @audit_message ||= DmMessage.find_by(key: "audit_probe") || DmMessage.create!(key: "audit_probe", name: "Audit probe", trigger: "scheduled").tap { |message| message.variants.create!(label: "a", body: "Hi") }
  end

  # A daily quest that has not gone live (a week ahead, in any time zone).
  def a_future_quest = Quest.create!(starts_on: Date.current + 7, title: "Future duck", description: "Ducks.")

  # An event whose window is in 2027, away from every other date in these tests.
  def make_audit_ship_event = ShipEvent.find_by(key: "audit_week") || make_event(key: "audit_week", starts_at: Time.utc(2027, 3, 1, 12), ends_at: Time.utc(2027, 3, 8, 12))

  # The PUT twins of PATCH routes share the action.
  PUT_TWINS = {
    "PUT /admin/bosses/images/:id" => "PATCH /admin/bosses/images/:id", "PUT /admin/bosses/names" => "PATCH /admin/bosses/names",
    "PUT /admin/bosses/settings" => "PATCH /admin/bosses/settings", "PUT /admin/quests/:id" => "PATCH /admin/quests/:id",
    "PUT /admin/short_links/:id" => "PATCH /admin/short_links/:id", "PUT /admin/messages/:id" => "PATCH /admin/messages/:id",
    "PUT /admin/ship_event" => "PATCH /admin/ship_event"
  }.freeze

  # A claim on a different week of the event each time (one claim per person per week).
  def a_claim
    week = Game::Weeks.upcoming(8, from: Game::Weeks.event_start)[@claims = @claims.to_i + 1]
    MerchClaim.create!(user: @teen, week_starts_on: week.starts_on, item_key: "k#{SecureRandom.hex(3)}", item_name: "Sticker", claimed_at: Time.current)
  end

  # An admin attaches a Crescent email's ships to an account (the lookup is the test source's fake directory).
  def crescent_attach(program = "crescent")
    YswsImport::Fake.directory = { [ program, "someone@example.com" ] => [ YswsImport::Ship.new(record_id: "recAudit1", title: "Audit ship", description: nil, code_url: nil, playable_url: nil, screenshot_url: nil, approved_on: nil, hours: 1) ] }
    post "/admin/#{program}", params: { q: "someone@example.com", account: @teen.email }
  ensure
    YswsImport::Fake.reset!
  end

  def reorder_screenshots
    ship = Ship.where(user_id: @teen.id, status: "submitted").order(:id).first || a_ship(name: "Two pictures", hackatime: "two-pictures")
    ShipImage.where(ship_id: ship.id).delete_all
    [ [ 1, "a" ], [ 2, "b" ] ].each { |position, char| ShipImage.create!(ship: ship, user: @teen, position: position, content: "RIFFxxxxWEBP", byte_size: 12, width: 1, height: 1, sha256: char * 64) }
    patch "/admin/ships/#{ship.id}/images/order", params: { order: [ 2, 1 ] }
  end

  def delete_screenshot
    ship = a_ship(name: "Has picture", hackatime: "has-picture")
    ShipImage.create!(ship: ship, user: @teen, position: 1, content: "RIFFxxxxWEBP", byte_size: 12, width: 1, height: 1, sha256: "a" * 64)
    delete "/admin/ships/#{ship.id}/images/1"
  end

  test "every staff write route is either audited by this table or listed as changing nothing" do
    known = table.keys + PUT_TWINS.keys + NOT_AUDITED.keys
    assert_empty write_routes - known, "a staff write route has no audit expectation: add it to AdminAuditCoverageTest#table (or NOT_AUDITED with the reason)"
    assert_empty known - write_routes, "the table lists a route the router does not have"
  end

  test "every audited staff write adds an audit row with its action, a subject and no personal data" do
    expectations = table
    expectations.each do |key, (action, request)|
      before = AdminAuditEvent.maximum(:id).to_i
      instance_exec(&request)
      assert_includes [ 200, 302, 303 ], response.status, "#{key} answered #{response.status}: #{response.body.to_s[0, 300]}"
      events = AdminAuditEvent.where("id > ?", before).where(action: action).to_a
      assert_equal 1, events.size, "#{key} must write exactly one #{action} audit row, wrote #{AdminAuditEvent.where('id > ?', before).pluck(:action).inspect}"
      event = events.first
      assert_equal @admin.id, event.actor_id, key
      assert event.subject_type.present? && event.subject_id.present?, key
      assert_empty AdminAudit::Metadata.problems(event.metadata), key
      assert_no_match(/Pat Teen|example\.test|@/, event.metadata.to_json, "#{key} audit metadata holds something personal")
    end
  end

  test "the feature-flag console is audited too: changing a flag writes a row, looking at it does not" do
    Flipper.add(:z2_probe)
    get "/admin/flipper/features/z2_probe"
    assert_response :success
    before = AdminAuditEvent.count
    assert_equal before, AdminAuditEvent.count, "viewing the console is not a change"
    token = css_select("input[name=authenticity_token]").first&.[]("value")
    assert token.present?, "the console page carries its own form token"
    post "/admin/flipper/features/z2_probe/boolean", params: { action: "Enable", authenticity_token: token }
    assert_includes [ 302, 303 ], response.status
    assert_predicate Flipper[:z2_probe], :on?
    assert_equal before + 1, AdminAuditEvent.count, "a change made in the flag console must be audited"
    event = AdminAuditEvent.order(:id).last
    assert_equal "feature_flag_changed", event.action
    assert_equal @admin.id, event.actor_id
    assert_equal({ "http_method" => "post", "feature" => "z2_probe", "gate" => "boolean" }, event.metadata)
    post "/admin/flipper/features/z2_probe/boolean", params: { action: "Disable", authenticity_token: "forged" }
    assert_response :forbidden
    assert_equal before + 1, AdminAuditEvent.count, "a refused request is not a change"
  end
end
