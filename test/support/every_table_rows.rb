require "test_helper"

# Builds one user with at least one row in EVERY table that holds something about a person (all the flagged features
# included), for the data-deletion tests. A new table that references users must get a row here: the schema guard
# and the all-flags deletion test fail until it does.
module EveryTableRows
  def user_with_rows_in_every_table
    user = users(:onboarded)
    Notification.create!(user: user, kind: "daily_reminder", status: "sent", scheduled_for: Time.current, due_at: Time.current, idempotency_key: "guard-#{user.id}")
    HourEntry.create!(user: user, local_date: Date.new(2026, 11, 10), seconds: 600, source: "manual", note: "guard", idempotency_key: "guard-#{user.id}")
    NotificationPreference.create!(user: user, kind: "ship_reminder", enabled: false)
    # An engine DM offered to the person (the message and its copy are catalogue, not personal: they stay when the person goes).
    guard_dm = DmMessage.create!(key: "guard_dm", name: "Guard", trigger: "scheduled")
    DmDecision.create!(user: user, ran_at: Time.current, trigger: "sync", level: "normal", candidates: [], suppressed: [], state: {})
    SignupLead.create!(email: "guard-#{user.id}@example.test", user: user, first_seen_at: Time.current, last_seen_at: Time.current, converted_at: Time.current)
    DmSend.create!(user: user, dm_message: guard_dm, subject_key: "guard", status: "sent", sent_at: Time.current, slack_channel: "D0GUARD01", slack_ts: "1700000000.000100", vars: { name: "guard" })
    project = Project.create!(user: user, name: "Guard project", kind: "game", based_on_tutorial: true, tutorial_url: "https://jams.hackclub.com/guard")
    project.hackatime_links.create!(user_id: user.id, hackatime_project: "guard-project", link_method: "manual")
    project.link_suggestions.create!(hackatime_project: "guard-other")
    Projects::Review.flag(project: project, reviewer: users(:new_user), preset: "Other", details: "guard") # reaches the teen only through the project
    CoinTransaction.create!(user: user, amount: 5, kind: "refund", idempotency_key: "guard-#{user.id}")
    guard_order = Order.create!(user: user, prize_key: "sticker_pack", prize_name: "Sticker pack", coins: 20, kind: "purchase", idempotency_key: "guard-#{user.id}")
    OrderEvent.create!(order: guard_order, actor_kind: "staff", action: "note_added", from_status: "requested", to_status: "requested", note: "guard")
    # What the order chose (the options themselves are catalogue, not personal: they stay when the person goes).
    guard_option = ShopOption.create!(group: ShopOptionGroup.create!(shop_item: ShopItem.find_by!(key: "sticker_pack"), key: "guard", label: "Guard"), key: "guard", label: "Guard")
    OrderOptionSelection.snapshot_of(guard_option, order: guard_order).save!
    OrderAddress.create!(order: guard_order, user: user, recipient_name: "Guard Person", line_1: "1 Example Street", city: "Exampleville", country: "US")
    AddressOffer.create!(user: user, draft_key: "guard-#{user.id}", payload: "[]", expires_at: 10.minutes.from_now)
    HourEntry.create!(user: user, local_date: Date.new(2026, 11, 9), seconds: 3600, source: "manual", note: "guard", hackatime_project: "guard-project", idempotency_key: "guard-ship-#{user.id}")
    # The tutorial answer (free text from a teen: what they changed to make it their own) lives on the ship row, which the database deletes with the person.
    Ship.create!(user: user, project: project, status: "submitted", description: "Guard ship", repo_url: "https://github.com/guard/ship", coded_seconds: 3600,
                 tutorial_based: true, made_it_own: "guard words about what was changed", tutorial_url: "https://jams.hackclub.com/guard",
                 window_start_date: Date.new(2026, 11, 9), window_end_date: Date.new(2026, 11, 9), daily_seconds: { "2026-11-09" => 3600 }, submitted_at: Time.current)
    ShipCutoffChange.create!(user: user, ship: Ship.find_by!(user: user), outcome: "recomputed", seconds_before: 7200, seconds_after: 3600, snapshot: {})
    HackatimeNameFloor.create!(user: user, hackatime_project: "guard-project", cutoff_date: Date.new(2026, 11, 8), cutoff_source: "approved_at", source_record_id: "recGuard#{user.id}", program: "Guard program")
    HackatimeNameRange.create!(user: user, hackatime_project: "guard-project", from_date: Date.new(2026, 11, 8), to_date: Date.new(2026, 11, 9), source_record_id: "recGuardRange#{user.id}", program: "Guard program")
    ShipImage.create!(ship: Ship.find_by!(user: user), user: user, position: 1, content: "RIFFguard", byte_size: 9, width: 1, height: 1, sha256: "a" * 64)
    # A screenshot that lives in R2 only (a key, no bytes), the way a flag-on upload leaves it. The key is made up: nothing here contacts R2. A cascade deletes
    # the row but never the object, so Privacy::Deleter must queue this key (ImageStore::Deletions.enqueue_for_users).
    ShipImage.create!(ship: Ship.find_by!(user: user), user: user, position: 2, content: nil, storage_key: ImageStore::Keys.generate(:ship), storage_content_type: "image/webp",
                      byte_size: 12, width: 1, height: 1, sha256: "c" * 64)
    DailyResult.create!(user: user, local_date: Date.new(2026, 11, 1), raw_seconds: 0, quick_met: false, goal_met: false,
                        streak_15: 0, goal_streak: 0, freeze_available: true)
    DayMark.create!(user: user, local_date: Date.new(2026, 11, 1), reached_at: Time.utc(2026, 11, 1, 12), source: "sync")
    WelcomeBackWindow.create!(user: user, starts_on: Date.new(2026, 11, 8), ends_on: Date.new(2026, 11, 10), idle_days: 7)
    ImportedShip.create!(user: user, ysws: "crescent", record_id: "recGuard#{user.id}", title: "Guard ship", description: "guard words", project: project)
    YswsParticipant.create!(ysws: "terra", email_digest: YswsParticipant.digest(user.email)) # Terra's list, by address: no key to users; Privacy::Deleter removes the matching row
    GithubConnection.create!(user: user, github_uid: "1", login: "guard-login", access_token: "guard-github-token", scopes: "read:user", connected_at: Time.current)
    CommitSkip.create!(user: user, project: project)
    HackatimeConnection.create!(user: user, hackatime_uid: "1", access_token: "guard-token", scopes: "profile read", connected_at: Time.current)
    HcaCredential.create!(user: user, access_token: "guard-hca-token", scopes: "openid address", expires_at: 1.day.from_now, connected_at: Time.current)
    HackatimeDayWindow.create!(user: user, local_date: Date.new(2026, 11, 9), starts_at: Time.utc(2026, 11, 9), ends_at: Time.utc(2026, 11, 10), hackatime_uid: "1")
    guard_week = Date.new(2099, 1, 2) # a Friday far after the event: a week nobody has reached
    MerchClaim.create!(user: user, week_starts_on: guard_week, item_key: "guard_item", item_name: "Guard item", claimed_at: Time.current)
    # A retired weekly quest with its completion (kept rows), and a daily quest attached to the person's ship and confirmed.
    guard_quest = Quest.new(starts_on: guard_week, title: "Guard weekly", legacy: true, goal_key: "add_project", reward_coins: 15).tap { |quest| quest.save!(validate: false) }
    daily_quest = Quest.new(starts_on: guard_week, title: "Guard daily", description: "guard words").tap { |quest| quest.save!(validate: false) }
    ShipQuest.create!(ship: Ship.find_by!(user_id: user.id), quest: daily_quest, user: user, confirmed_at: Time.current,
                      coin_transaction: CoinTransaction.find_by!(user: user, idempotency_key: "guard-#{user.id}"))
    ActiveQuest.create!(user: user, quest: daily_quest, created_at: Time.current)
    QuestCompletion.create!(user: user, quest: guard_quest, completed_at: Time.current, coin_transaction: CoinTransaction.find_by!(user: user, idempotency_key: "guard-#{user.id}"))
    PlinkoDrop.create!(user: user, dropped_at: Time.current, local_date: Date.new(2026, 11, 9), slot: 4, points: 50, seed: 1, idempotency_key: "guard-drop-#{user.id}")
    PlinkoPlayer.create!(user: user, nickname: "Guard Otter #{user.id}", leaderboard_opt_in: true)
    guard_answer = NpsResponse.create!(user: user, score: 9, doing_well: "guard", improve: "guard", answered_at: Time.current, prompt_window_date: Date.new(2026, 11, 9))
    NpsAirtablePush.find_or_create_by!(nps_response: guard_answer) # already queued when a test turns the nps_airtable flag on
    NpsState.create!(user: user, last_answered_at: Time.current)
    NpsAsk.create!(user: user, stage: "played", opened_at: Time.current) # an open staged survey ask: stages, no words
    crew = Team.create!(name: "Guard crew", invite_token: Team.new_token, invite_expires_at: 1.day.from_now)
    TeamMembership.create!(team: crew, user: user, joined_at: Time.current)
    TeamCooldown.create!(user: user, left_at: Time.current)
    TeamJoinRequest.create!(team: crew, user: user, decided_by: users(:new_user), status: "declined", decided_at: Time.current)
    TeamPayout.create!(user: user, ship: Ship.find_by!(user_id: user.id), team: crew, coins: 1, matched_days: 1)
    UnifiedAirtablePush.find_or_create_by!(ship: Ship.find_by!(user_id: user.id)) # the outbox row of a ship's push to the Unified YSWS DB; reaches the person through the ship
    UserNote.create!(user: user, author: users(:new_user), body: "guard note", created_at: Time.current)
    AdminToken.generate!(user: user, name: "Guard laptop") # a staff member's admin MCP token goes with them (ON DELETE CASCADE)
    # The staff audit trail: a row about the person (Privacy::Deleter removes it), a row about one of their orders (kept, ids only)
    # and a row where they are the staff member who acted (the actor is nulled, never deleted: other people's history).
    AdminAudit.record!(actor: users(:new_user), action: "coins_adjusted", subject: user, metadata: { coins: 5, reason: "Jamie Doe asked on Slack" })
    AdminAudit.record!(actor: users(:new_user), action: "order_held", subject: guard_order, metadata: { order_id: guard_order.id })
    AdminAudit.record!(actor: user, action: "user_viewed", subject: users(:new_user))
    # First-party analytics: a visit (stamped with the person at sign-in), an event of that visit and a day of presence, all deleted with them.
    visit = AnalyticsVisit.create!(visit_key: "guard#{user.id}".ljust(22, "x"), user: user, started_at: Time.current, referral_slug: "haven", entry_route: "landing#show")
    AnalyticsEvent.create!(name: "landing_viewed", user: user, visit: visit, occurred_at: Time.current)
    AnalyticsSiteDay.create!(user: user, day: Date.new(2026, 11, 9))
    # The Slack picture is in R2 too (made-up key, see above).
    SlackProfile.create!(user: user, display_name: "Guard", status: "ok", picture_storage_key: ImageStore::Keys.generate(:avatar), picture_storage_content_type: "image/webp",
                         picture_bytes: 12, picture_sha256: "d" * 64)
    # The R2 deletion outbox: an object waiting to be deleted. It belongs to nobody (a random key, counters, times), so it survives a person's deletion
    # untouched and must hold nothing that finds them again.
    # The ship event's staff grant (the event itself is not personal); the person is also the staff member who granted another's, which is nulled.
    ShopItem.find_by(key: "event_sticker") || ShopItem.create!(key: "event_sticker", name: ShipEvents::PRIZE_NAME, description: "A limited-edition sticker.", coins: 0, tier: "shop", kind: "event", position: ShopItem.maximum(:position).to_i + 1)
    guard_event = ShipEvent.create!(key: "guard_event", name: "Guard event", starts_at: Time.utc(2026, 11, 1), ends_at: Time.utc(2026, 11, 8), prize_key: "event_sticker")
    ShipEventGrant.create!(ship_event: guard_event, user: user, granted_by: users(:new_user), note: "guard")
    ShipEventGrant.create!(ship_event: guard_event, user: users(:new_user), granted_by: user)
    R2Deletion.create!(object_key: ImageStore::Keys.generate(:ship))
    user
  end
end
