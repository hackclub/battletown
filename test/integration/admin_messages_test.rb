require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/notifications_helper"
require_relative "../support/dms_helper"

# /admin/messages: the DM admin pages. Nothing here reaches Slack (a FakeAdapter stands in).
class AdminMessagesTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include NotificationsHelper
  include DmsHelper

  setup do
    @admin = users(:onboarded)
    @admin.update_columns(slack_id: "UADMINONE")
    @message = create_dm(variants: [ { label: "a", body: "Hi {name}" }, { label: "b", body: "Hey {name}, your {prize}" } ], enabled: false)
    @a, @b = @message.variants.to_a
    @player = users(:new_user)
    @player.update_columns(display_name: "Pat Teen", prize_key: nil, slack_id: "UPLAYERONE")
  end

  # The controller asks Notifications::Slack.adapter; a test hands it a fake (no network, no token).
  def with_adapter(adapter)
    original = Notifications::Slack.method(:adapter)
    Notifications::Slack.define_singleton_method(:adapter) { adapter }
    yield
  ensure
    Notifications::Slack.define_singleton_method(:adapter, original)
  end

  test "the index shows the DM health charts: messages per person, DM to ship and mutes" do
    as_admin(@admin)
    get admin_messages_path
    assert_response :success
    assert_select "#dm-health"
    assert_select ".admin-dm-health figure.admin-chart", 6
    assert_select ".admin-dm-health .admin-chart__values text.admin-chart__value"
  end

  test "the index shows each message's lane, the fatigue levels, the held-back table and a swallowed-critical count of zero" do
    as_admin(@admin)
    DmDecision.create!(user: @player, ran_at: Time.current, trigger: "sync", level: "quiet", winner_key: nil, candidates: [ { "key" => "x" } ],
                       suppressed: [ { "key" => "commit_reminder", "lane" => "comfort", "reason" => "budget" } ], state: {})
    get admin_messages_path
    assert_response :success
    assert_select "#swallowed-critical .badge[data-variant=success]", "0"
    assert_select "td[data-label=Lane]"
    assert_select "caption", text: "Held back"
    assert_select "td", text: /commit_reminder: budget/
  end

  test "a swallowed critical message turns the count red and is marked in the held-back table" do
    as_admin(@admin)
    DmDecision.create!(user: @player, ran_at: Time.current, trigger: "tick", level: "normal", winner_key: nil, candidates: [], swallowed_critical: true,
                       suppressed: [ { "key" => "ship_costing", "lane" => "critical", "reason" => "engine_declined" } ], state: {})
    get admin_messages_path
    assert_select "#swallowed-critical .badge[data-variant=destructive]", "1"
    assert_select "td", text: /CRITICAL/
  end

  test "the editor saves a lane, and refuses one that does not exist" do
    as_admin(@admin)
    patch admin_message_path(@message), params: form(lane: "critical")
    assert_equal "critical", @message.reload.lane
    patch admin_message_path(@message), params: form(lane: "urgent")
    assert_response :unprocessable_content
    assert_equal "critical", @message.reload.lane
  end

  def form(**overrides)
    { message: { lane: "comfort", name: "Cheer", description: "d", trigger: "scheduled", audience: "everyone", cooldown_hours: "12", max_sends_per_user: "", holdout_percent: "10", enabled: "0",
                 variants: { "1" => { id: @a.id, label: "a", body: "Hi {name}", weight: "1", active: "1" },
                             "2" => { id: @b.id, label: "b", body: "Hey {name}", weight: "2", active: "1", buttons: { "1" => { label: "Open", kind: "link", target: "{dashboard_url}", style: "" } } } } }.deep_merge(overrides) }
  end

  test "a signed-out visitor and a non-admin get a 404 everywhere" do
    get admin_messages_path
    assert_response :not_found
    sign_in_as(@player)
    [ [ :get, admin_messages_path ], [ :get, edit_admin_message_path(@message) ], [ :post, preview_admin_messages_path ], [ :patch, toggle_admin_message_path(@message) ],
      [ :post, send_test_admin_message_path(@message) ], [ :post, start_test_admin_message_path(@message) ] ].each do |verb, path|
      public_send(verb, path)
      assert_response :not_found, "#{verb} #{path}"
    end
  end

  test "the list shows each message with its state, and says whether sending is on" do
    as_admin(@admin)
    get admin_messages_path
    assert_response :success
    assert_select "table.dm-table tbody tr", 1
    assert_match "Sending is off on this server", response.body
    with_env("NOTIFICATIONS_ENABLED" => "true") do
      get admin_messages_path
      assert_match "Sending is on on this server", response.body
    end
  end

  test "making a message saves its variants and buttons, starts it off and is audited without the wording" do
    as_admin(@admin)
    assert_difference [ "DmMessage.count", "AdminAuditEvent.count" ], 1 do
      post admin_messages_path, params: { message: { key: "nudge_two", name: "Nudge two", trigger: "after_sync", audience: "players", cooldown_hours: "6", holdout_percent: "0",
                                                    counts_toward_caps: "1", enabled: "0",
                                                    variants: { "5" => { label: "only", body: "Hi {name}", weight: "1", active: "1",
                                                                         buttons: { "1" => { label: "Go", kind: "link", target: "{dashboard_url}" }, "2" => { label: "Yes", kind: "action", target: "yes" } } } } } }
    end
    message = DmMessage.find_by!(key: "nudge_two")
    assert_redirected_to edit_admin_message_path(message)
    assert_not message.enabled?
    variant = message.variants.first
    assert_equal [ { "label" => "Go", "kind" => "link", "url_template" => "{dashboard_url}" }, { "label" => "Yes", "kind" => "action", "action_id" => "yes" } ], variant.buttons
    event = AdminAuditEvent.order(:id).last
    assert_equal [ "dm_message_created", @admin.id ], [ event.action, event.actor_id ]
    assert_no_match(/Hi \{name\}/, event.metadata.to_json)
  end

  test "a bad form is refused with every problem listed and nothing saved" do
    as_admin(@admin)
    assert_no_difference "DmMessage.count" do
      post admin_messages_path, params: { message: { key: "Bad Key", name: "", trigger: "after_sync", audience: "everyone", cooldown_hours: "1", holdout_percent: "0",
                                                    variants: { "1" => { label: "", body: "", weight: "1", active: "1" } } } }
    end
    assert_response :unprocessable_content
    assert_select ".error-summary li", minimum: 3
  end

  test "saving changes the message, adds and removes variants, and writes one audit row" do
    as_admin(@admin)
    params = form(variants: { "2" => { _destroy: "1" }, "3" => { label: "c", body: "New {name}", weight: "1", active: "1" } })
    assert_difference "AdminAuditEvent.count", 1 do
      patch admin_message_path(@message), params: params
    end
    assert_redirected_to edit_admin_message_path(@message)
    assert_equal 12, @message.reload.cooldown_hours
    assert_equal 10, @message.holdout_percent
    assert_equal %w[a c], @message.variants.reload.map(&:label)
    event = AdminAuditEvent.order(:id).last
    assert_equal "dm_message_updated", event.action
    assert_includes event.metadata["changed"], "cooldown_hours"
  end

  test "a message cannot be left on with no active variant" do
    as_admin(@admin)
    patch admin_message_path(@message), params: form(enabled: "1", variants: { "1" => { active: "0" }, "2" => { active: "0" } })
    assert_response :unprocessable_content
    assert_not @message.reload.enabled?
  end

  test "the switch turns a message on and off, audited, and refuses one with nothing to send" do
    as_admin(@admin)
    assert_difference "AdminAuditEvent.count", 1 do
      patch toggle_admin_message_path(@message)
    end
    assert @message.reload.enabled?
    patch toggle_admin_message_path(@message)
    assert_not @message.reload.enabled?
    @message.variants.update_all(active: false)
    patch toggle_admin_message_path(@message)
    assert_not @message.reload.enabled?
  end

  test "the preview fills a chosen player's values and says why a wording cannot be sent to them" do
    as_admin(@admin)
    intro = create_dm(key: "intro", variants: [ { label: "x", body: "Your {prize}" } ])
    post preview_admin_messages_path, params: { message_id: intro.id, player_id: @player.id, message: { variants: { "1" => { label: "x", body: "Your {prize}", active: "1" } } } }
    assert_response :success
    assert_select ".dm-preview__problems", text: /\{prize\} has no value/
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: @player.id, message: { variants: { "1" => { label: "a", body: "Hi {name}", active: "1" } } } }
    assert_select ".slack-msg__text", text: "Hi Pat"
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: "sample", message: { variants: { "1" => { label: "b", body: "Hey {nme}", active: "1" } } } }
    assert_select ".dm-preview__problems", text: /\{nme\} is not a variable/
  end

  test "the player search finds players by display name and never staff" do
    as_admin(@admin)
    get players_admin_messages_path(q: "pat")
    assert_select "option", text: "Pat Teen"
    get players_admin_messages_path(q: "Veteran")
    assert_select "option", text: "Veteran", count: 0
  end

  test "starting a new test sets the start time and clears a winner; picking and clearing a winner work and are audited" do
    as_admin(@admin)
    patch pick_winner_admin_message_path(@message, variant_id: @a.id)
    assert_equal @a.id, @message.reload.winner_variant_id
    patch clear_winner_admin_message_path(@message)
    assert_nil @message.reload.winner_variant_id
    @message.update!(winner_variant_id: @a.id)
    travel_to Time.utc(2026, 12, 9, 12) do
      post start_test_admin_message_path(@message)
      assert_equal Time.utc(2026, 12, 9, 12), @message.reload.test_started_at
    end
    assert_nil @message.winner_variant_id
    assert_equal %w[dm_winner_picked dm_winner_cleared dm_test_started], AdminAuditEvent.order(:id).last(3).map(&:action)
    @b.update!(active: false)
    patch pick_winner_admin_message_path(@message, variant_id: @b.id)
    assert_nil @message.reload.winner_variant_id, "a variant that is off cannot win"
  end

  test "the page shows the A/B numbers and the recent sends with names, never Slack ids or emails, and marks test sends" do
    as_admin(@admin)
    DmSend.create!(user: @player, dm_message: @message, dm_variant: @a, subject_key: "x", status: "sent", sent_at: Time.current, clicked_at: Time.current, converted_at: Time.current)
    DmSend.create!(user: @admin, dm_message: @message, dm_variant: @a, subject_key: "t", status: "sent", sent_at: Time.current, test: true)
    get edit_admin_message_path(@message)
    assert_response :success
    assert_match "Pat Teen", response.body
    assert_no_match(/UPLAYERONE|UADMINONE|new@example\.com|done@example\.com/, response.body)
    assert_select ".badge", text: "Test"
    assert_select "tbody tr th[scope=row]", text: "a"
  end

  GIF = "https://media.giphy.com/media/rXQ5Aex4FZiej6sKTZ/giphy.gif".freeze

  test "a variant's GIF pool is saved from the form, a half-filled row is refused and an empty one is skipped" do
    as_admin(@admin)
    gifs = { "1" => { url: GIF, alt: "Confetti" }, "2" => { url: "", alt: "" } }
    patch admin_message_path(@message), params: form(variants: { "1" => { gifs: gifs } })
    assert_redirected_to edit_admin_message_path(@message)
    assert_equal [ { "url" => GIF, "alt" => "Confetti" } ], @a.reload.gifs

    patch admin_message_path(@message), params: form(variants: { "1" => { gifs: { "1" => { url: "http://insecure.example/x.gif", alt: "x" } } } })
    assert_response :unprocessable_content
    assert_equal [ { "url" => GIF, "alt" => "Confetti" } ], @a.reload.gifs
  end

  test "the edit page offers the Save Point pools and the preview draws the GIF, with a note while DM_GIFS is off" do
    as_admin(@admin)
    @a.update!(gifs: [ { "url" => GIF, "alt" => "Confetti" } ])
    get edit_admin_message_path(@message)
    assert_select "select[data-message-gifs-target=pool] option[value=celebration]"
    assert_select ".dm-gif img.dm-thumb[src=?]", GIF

    with_env("DM_GIFS" => nil) do
      post preview_admin_messages_path, params: { message_id: @message.id, player_id: "sample", message: { variants: { "1" => { label: "a", body: "Hi {name}", active: "1", gifs: { "1" => { url: GIF, alt: "Confetti" } } } } } }
    end
    assert_select ".slack-msg__gif img[src=?]", GIF
    assert_select ".dm-preview__gifnote", text: /GIFs are off on this server \(DM_GIFS\)/
    with_env("DM_GIFS" => "1") do
      post preview_admin_messages_path, params: { message_id: @message.id, player_id: "sample", message: { variants: { "1" => { label: "a", body: "Hi", active: "1" } } } }
    end
    assert_select ".dm-preview__gifnote", count: 0
    assert_select ".slack-msg__gif", count: 0
  end

  test "recent sends show the GIF that went out and the A/B panel counts sends, clicks and conversions per GIF" do
    as_admin(@admin)
    DmSend.create!(user: @player, dm_message: @message, dm_variant: @a, subject_key: "g1", status: "sent", sent_at: Time.current, gif_url: GIF, clicked_at: Time.current)
    DmSend.create!(user: @admin, dm_message: @message, dm_variant: @a, subject_key: "g2", status: "sent", sent_at: Time.current, gif_url: GIF, test: true)
    get edit_admin_message_path(@message)
    assert_select "td img.dm-thumb[src=?]", GIF
    assert_select "table[aria-label], caption", text: /Results by GIF/
    row = Dms::Stats.for_gifs(@message).sole
    assert_equal [ GIF, 1, 1, 0 ], [ row.url, row.sent, row.clicked, row.converted ]
  end

  BUILDER = { "blocks" => [
    { "type" => "header", "text" => { "type" => "plain_text", "text" => "Big day, {name}", "emoji" => true } },
    { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "You *shipped* it" },
      "accessory" => { "type" => "button", "text" => { "type" => "plain_text", "text" => "Open" }, "url" => "{dashboard_url}", "action_id" => "button-action" } },
    { "type" => "rich_text", "elements" => [ { "type" => "rich_text_list", "style" => "bullet", "indent" => 0,
                                               "elements" => [ { "type" => "rich_text_section", "elements" => [ { "type" => "text", "text" => "first", "style" => { "bold" => true } } ] } ] } ] }
  ] }.freeze

  test "a variant can be only pasted Block Kit: the notification text is taken from it, and the audit trail has no wording" do
    as_admin(@admin)
    post admin_messages_path, params: { message: { key: "kit_one", name: "Kit", trigger: "after_sync", audience: "players", cooldown_hours: "6", holdout_percent: "0", enabled: "0",
                                                   variants: { "1" => { label: "only", body: "", blocks_json: JSON.pretty_generate(BUILDER), weight: "1", active: "1" } } } }
    message = DmMessage.find_by!(key: "kit_one")
    assert_redirected_to edit_admin_message_path(message)
    variant = message.variants.sole
    assert_equal BUILDER["blocks"], variant.blocks
    assert_equal "Big day, {name}", variant.body
    assert_no_match(/Big day|shipped/, AdminAuditEvent.order(:id).last.metadata.to_json)

    get edit_admin_message_path(message)
    assert_select "details.dm-blocks[open] textarea[name='message[variants][0][blocks_json]']", text: /Big day, \{name\}/
  end

  test "the notification text taken from the blocks follows them when they change, until staff type their own" do
    as_admin(@admin)
    kit = ->(header) { JSON.generate({ blocks: [ BUILDER["blocks"].first.merge("text" => { "type" => "plain_text", "text" => header }) ] }) }
    patch admin_message_path(@message), params: form(variants: { "1" => { body: "", blocks_json: kit.call("Big day, {name}") } })
    assert_equal "Big day, {name}", @a.reload.body
    patch admin_message_path(@message), params: form(variants: { "1" => { body: "Big day, {name}", blocks_json: kit.call("Huge news, {name}") } })
    assert_equal "Huge news, {name}", @a.reload.body, "the box still held the words from the old blocks"
    patch admin_message_path(@message), params: form(variants: { "1" => { body: "My own words", blocks_json: kit.call("Other news") } })
    assert_equal "My own words", @a.reload.body
  end

  test "Block Kit with no words to take the notification text from, or a button nothing answers, is refused on save and in the preview" do
    as_admin(@admin)
    picture = JSON.generate([ { "type" => "image", "image_url" => "https://x.example/a.png", "alt_text" => "a cat" } ])
    patch admin_message_path(@message), params: form(variants: { "1" => { body: "", blocks_json: picture } })
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: "Variant a: Message text is needed: the Block Kit has no words to take the notification text from"
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: "sample", message: { variants: { "1" => { label: "a", body: "", blocks_json: picture, active: "1" } } } }
    assert_select ".dm-preview__problems li", text: /Message text is needed/

    click_me = JSON.generate({ blocks: [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Hi" },
                                           "accessory" => { "type" => "button", "text" => { "type" => "plain_text", "text" => "Click Me" }, "value" => "click_me_123", "action_id" => "button-action" } } ] })
    patch admin_message_path(@message), params: form(variants: { "1" => { blocks_json: click_me } })
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Block Kit has a button with no url \("Click Me"\), and nothing answers it in a DM: give it a url/
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: "sample", message: { variants: { "1" => { label: "a", body: "Hi", blocks_json: click_me, active: "1" } } } }
    assert_select ".dm-preview__problems li", text: /button with no url/
    assert_select ".dm-preview__ok", count: 0
  end

  test "Block Kit that is not valid JSON is refused with the reason, and the box keeps what was typed" do
    as_admin(@admin)
    patch admin_message_path(@message), params: form(variants: { "1" => { blocks_json: '{"blocks": [ {"type": "divider",} ]}' } })
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Variant a: Block Kit could not be read\. That is not valid JSON/
    assert_select "details.dm-blocks[open] textarea", text: '{"blocks": [ {"type": "divider",} ]}'
    assert_nil @a.reload.blocks

    patch admin_message_path(@message), params: form(variants: { "1" => { blocks_json: JSON.generate([ { "type" => "actions", "elements" => [ { "type" => "static_select" } ] } ]) } })
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /static_select, but nothing answers it in a DM/
  end

  test "the preview draws pasted Block Kit like Slack and links to Block Kit Builder with the filled-in blocks" do
    as_admin(@admin)
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: @player.id,
                                                message: { variants: { "1" => { label: "a", body: "", blocks_json: JSON.generate(BUILDER), active: "1" } } } }
    assert_response :success
    assert_select ".slack-blocks .slack-block--header", text: "Big day, Pat"
    assert_select ".slack-blocks .slack-block--section strong", text: "shipped"
    assert_select ".slack-blocks .slack-block__accessory .slack-msg__button", text: "Open"
    assert_select ".slack-blocks ul.slack-rich__list li strong", text: "first"
    assert_select ".slack-msg__text--raw", count: 0
    link = css_select(".dm-preview__builder a").sole
    assert_equal [ "_blank", "noopener noreferrer" ], [ link["target"], link["rel"] ]
    assert link["href"].start_with?("https://app.slack.com/block-kit-builder/#")
    assert_equal "Big day, Pat", JSON.parse(CGI.unescape(link["href"].split("#", 2).last))["blocks"].first["text"]["text"]
    assert_select ".dm-preview__notification", text: "Notification text: Big day, Pat"
    assert_select ".dm-preview__ok"
  end

  test "the preview escapes a player's values and the pasted JSON, and never links or shows a non-web address" do
    as_admin(@admin)
    @player.update_columns(display_name: "<script>alert(1)</script> Teen")
    hostile = [ { "type" => "header", "text" => { "type" => "plain_text", "text" => "Hi {name}" } },
                { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Hey {name} <img src=x onerror=alert(1)>" } },
                { "type" => "image", "image_url" => "javascript:alert(1)", "alt_text" => "\"><script>alert(2)</script>" },
                { "type" => "rich_text", "elements" => [ { "type" => "rich_text_section", "elements" => [ { "type" => "link", "url" => "javascript:alert(3)", "text" => "<b>click</b>" },
                                                                                                        { "type" => "text", "text" => "{name}", "style" => { "code" => true } } ] } ] },
                { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "<i>go</i>" }, "url" => "javascript:alert(4)" } ] } ]
    post preview_admin_messages_path, params: { message_id: @message.id, player_id: @player.id,
                                                message: { variants: { "1" => { label: "a", body: "", blocks_json: JSON.generate(hostile), active: "1" } } } }
    assert_response :success
    assert_no_match(/<script|<img src=x|<b>click|<i>go/, response.body)
    assert_select "[href^='javascript'], [src^='javascript'], [title^='javascript']", count: 0
    assert_select ".slack-block--header", text: "Hi <script>alert(1)</script>"
    assert_select ".slack-block--rich code", text: "<script>alert(1)</script>"
    assert_select ".slack-block--rich a", count: 0
  end

  test "send test to me goes only to the signed-in admin's Slack id, makes a test send, and works with the message off" do
    as_admin(@admin)
    @admin.update_columns(slack_id: "UADMINONE") # signing in refreshes the account, so set it after
    adapter = FakeAdapter.new
    with_adapter(adapter) do
      assert_difference "AdminAuditEvent.count", 1 do
        post send_test_admin_message_path(@message), params: { variant_id: @a.id, player_id: @player.id, slack_id: "UATTACKER", user_id: @player.id }
      end
    end
    assert_redirected_to edit_admin_message_path(@message)
    assert_equal [ "UADMINONE" ], adapter.calls.map { |call| call[:slack_id] }, flash.to_h.inspect
    assert_equal "Hi Pat", adapter.calls.first[:text]
    send = DmSend.find_by!(test: true)
    assert_equal [ @admin.id, "sent" ], [ send.user_id, send.status ]
    assert_empty Dms::Stats.for_message(@message).reject { |row| row.assigned.zero? }
    assert_equal "dm_test_sent", AdminAuditEvent.order(:id).last.action
  end

  test "send test to me refuses with a clear message when the admin has no Slack id" do
    as_admin(@admin)
    @admin.update_columns(slack_id: nil)
    adapter = FakeAdapter.new
    with_adapter(adapter) do
      post send_test_admin_message_path(@message), params: { variant_id: @a.id }
    end
    assert_empty adapter.calls
    follow_redirect!
    assert_match "no Slack id", response.body
  end
end
