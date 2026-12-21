# The one staff audit trail (table admin_audit_events, model AdminAuditEvent, page /admin/audit). Every staff action that
# changes something, or opens something sensitive, writes one row here:
#
#   AdminAudit.record!(actor: current_user, action: "hours_adjusted", subject: user,
#                      metadata: { local_date: "2026-11-10", seconds: -600, reason: "Counted twice" })
#
# - `actor` is the signed-in staff member (a saved User). The row keeps only their id, and it is nulled if they are deleted.
# - `action` must be in ACTIONS (below); an unknown one raises ActiveRecord::RecordInvalid, so a typo fails loudly.
# - `subject` is the record acted on (only its class name and id are stored) or a [type, id] pair.
# - `metadata` is a flat Hash: snake_case keys, values that are integers, booleans, nil, dates or short strings (200 characters
#   at most). Use it for ids, amounts, reason codes and the short reason a staff member typed. NEVER put names, emails, Slack
#   or Hack Club Auth ids, free text a teen wrote, or anything a screen showed; AdminAudit::Metadata refuses keys and values
#   that look personal. The detail of a change lives in the ledger or the changed row, not here.
# - Call it INSIDE the transaction that makes the change, so the change and its audit row commit or roll back together.
# - Rows are immutable once written.
#
# To add an action, put its name in your area's constant below (one line each, so branches do not collide). The page prints
# the action name with spaces, so no other change is needed.
module AdminAudit
  USER_ACTIONS = %w[
    user_viewed
    hours_adjusted
    coins_adjusted
    user_note_added
    time_simulated
    simulated_time_removed
  ].freeze
  # The survey page: who wrote an answer (opening it), and the two ways staff change the Airtable push's outbox (a retry of refused answers,
  # settling one that may have landed). Ids, counts and the outcome only: never an email, a text or a token.
  NPS_ACTIONS = %w[
    nps_comment_author_viewed
    nps_airtable_retry
    nps_airtable_resolve
  ].freeze
  # The Unified YSWS push page (/admin/unified): the two ways staff change its outbox (a retry of refused ships, settling one that may have
  # landed). Ids, counts and the outcome only: never an email, a URL or a token.
  UNIFIED_ACTIONS = %w[
    unified_airtable_retry
    unified_airtable_resolve
  ].freeze
  # Shop-item management adds its actions here.
  SHOP_ACTIONS = %w[
    shop_item_created
    shop_item_updated
    shop_item_archived
    shop_item_restored
    shop_item_reordered
    shop_item_costs_updated
    shop_item_price_applied
    shop_option_group_created
    shop_option_group_updated
    shop_option_group_archived
    shop_option_group_restored
    shop_option_group_deleted
    shop_option_created
    shop_option_updated
    shop_option_archived
    shop_option_restored
    shop_option_deleted
    shop_items_merged
  ].freeze
  # Project and ship review adds its actions here.
  REVIEW_ACTIONS = %w[
    project_reviewed
    project_flagged
    project_cleared
    project_note_added
  ].freeze
  # The ship review page: a ship sent back as "changes needed", an approval that lifted a blocker with a typed reason, and a fix to a submission's snapshot.
  SHIP_REVIEW_ACTIONS = %w[
    ship_changes_needed
    ship_approval_overridden
    ship_snapshot_edited
    ship_double_claim_cutoff_lifted
    ship_double_claim_returned
    ship_fraud_rechecked
  ].freeze

  # Orders (Orders::* services and the CSV export): ids, statuses and reason codes only, never a note or a tracking number.
  ORDER_ACTIONS = %w[
    order_held
    order_released
    order_shipped
    order_fulfilled
    order_cancelled
    order_refunded
    order_tracking_updated
    order_paid_recorded
    order_note_added
    order_exported
    order_address_revealed
    order_address_purged
    order_options_changed
    orders_sent_to_theseus
  ].freeze

  # The boss chain at /admin/bosses: the picture library, the name list, the next-boss settings and "Start the chain". Ids, counts and field
  # names only: never a boss name, a description or a file name. `boss_created` and `boss_updated` are from the weekly bosses; they stay
  # in the allowlist (in OTHER_ACTIONS) so old rows still validate and filter.
  BOSS_ACTIONS = %w[
    boss_image_added
    boss_image_updated
    boss_image_removed
    boss_names_updated
    boss_names_cleared
    boss_settings_updated
    boss_started
  ].freeze

  # Everything else staff can change: ship decisions (they pay coins), screenshot removal, the old weekly bosses and quests, crews,
  # merch-track claims and the feature-flag console. Ids, amounts and codes only (the reason a teen is shown stays on the ship).
  OTHER_ACTIONS = %w[
    ship_approved
    ship_ai_coding_set
    ship_figures_set
    ship_rejected
    ship_screenshot_removed
    ship_screenshot_changed
    ship_screenshots_reordered
    boss_created
    boss_updated
    short_link_created
    short_link_updated
    quest_created
    quest_updated
    quest_deleted
    quests_bulk_created
    crew_dissolved
    merch_claim_fulfilled
    merch_claim_cancelled
    merch_claim_week_resolved
    feature_flag_changed
    ysws_ships_attached
    ysws_participants_loaded
    ship_event_saved
    ship_event_granted
  ].freeze

  # The admin MCP server (AdminMcp, /admin/mcp and /admin/tokens): every tool call (the tool's name and the record ids it named, never text), a
  # token made or revoked, and a pre-review saved into a ship's review draft (which checks were suggested and which a reviewer had already answered).
  MCP_ACTIONS = %w[
    mcp_tool_called
    admin_token_created
    admin_token_revoked
    ship_prereviewed
  ].freeze

  # The engine DM pages (/admin/messages): a message made or changed, switched on or off, a new A/B test started, a winner picked or cleared, and a test sent to the
  # staff member's own Slack. Ids, counts, the message's key and field names only: never the wording or a player.
  DM_ACTIONS = %w[
    dm_message_created
    dm_message_updated
    dm_message_toggled
    dm_test_started
    dm_winner_picked
    dm_winner_cleared
    dm_test_sent
  ].freeze

  ACTIONS = (USER_ACTIONS + NPS_ACTIONS + UNIFIED_ACTIONS + SHOP_ACTIONS + REVIEW_ACTIONS + SHIP_REVIEW_ACTIONS + ORDER_ACTIONS + BOSS_ACTIONS + OTHER_ACTIONS + MCP_ACTIONS + DM_ACTIONS).freeze

  module_function

  def record!(actor:, action:, subject:, metadata: {})
    raise ArgumentError, "actor must be a saved User" unless actor.is_a?(User) && actor.persisted?

    type, id = subject_parts(subject)
    AdminAuditEvent.create!(actor: actor, action: action.to_s, subject_type: type, subject_id: id,
                            metadata: Metadata.normalise(metadata), created_at: Time.current)
  end

  # A change the app made by itself (no staff member did it): the actor is empty and the metadata says `by: "system"`. Used when simulated time
  # is taken off an account that is no longer staff (StaffSimulation.remove_all!).
  def record_system!(action:, subject:, metadata: {})
    type, id = subject_parts(subject)
    AdminAuditEvent.create!(actor: nil, action: action.to_s, subject_type: type, subject_id: id,
                            metadata: Metadata.normalise(metadata.merge(by: "system")), created_at: Time.current)
  end

  # Like record!, but writes nothing when the same actor already recorded the same action on the same subject within
  # `within` (a page view repeated by refreshing). Returns the new row, or nil when one was already recent.
  def record_once!(actor:, action:, subject:, within:, metadata: {})
    type, id = subject_parts(subject)
    recent = AdminAuditEvent.where(actor_id: actor.id, action: action.to_s, subject_type: type, subject_id: id, created_at: within.ago..)
    return nil if recent.exists?

    record!(actor: actor, action: action, subject: [ type, id ], metadata: metadata)
  end

  def subject_parts(subject)
    case subject
    when Array then [ subject.first.to_s, Integer(subject.last) ]
    else
      raise ArgumentError, "subject must be a saved record or a [type, id] pair" unless subject.respond_to?(:id) && subject.id

      [ subject.class.name, subject.id ]
    end
  end
end
