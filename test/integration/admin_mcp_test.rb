require "test_helper"
require_relative "../support/admin_mcp_helpers"
require_relative "../support/ships_test_support"
require_relative "../support/fraudy_helper"

# The admin MCP server (Admin::McpController, AdminMcp): who may use it, how a call is audited and fenced, and every tool.
class AdminMcpTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include AdminMcpHelpers
  include ShipsTestSupport
  include FraudyHelper

  TOOLS = %w[admin_summary audit_log describe_schema find_people find_projects find_ships funnel get_person get_project get_ship get_ship_screenshot
             list_orders list_quests mark_order_shipped metrics prereview_ship query_sql set_reviewer_ai set_reviewer_figures].freeze
  WRITES = %w[prereview_ship set_reviewer_ai set_reviewer_figures mark_order_shipped].freeze
  ACTIVITY = { repo: "public", source: "github", info: {}, readme: 1234, all_authors: false, others_commits: 0,
               commits: [ { sha: "abc1234def", short: "abc1234", message: "Add cows", body: "", at: Time.utc(2026, 11, 9, 15).to_f, seconds: 1800, additions: 10, deletions: 2 } ],
               spans: [], from: Time.utc(2026, 11, 9).to_f, to: Time.utc(2026, 11, 10).to_f, uncommitted: 600 }.freeze

  setup do
    @staff = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", email: "casey@example.com", slack_id: "U0CASEY")
    @token, @record = mcp_token_for(@staff)
    @project = make_project(@teen, name: "Cow Game")
    code(@teen, Date.new(2026, 11, 9), 2 * HOUR)
    @ship = submit_ship(@project, demo_url: "https://play.example.com/cows")
  end

  # get_ship reads GitHub, Hackatime and Lapse, as the review page does: the test answers for them.
  def with_review_sources(activity = ACTIVITY, readme: { text: "# Cows\n\nA cow game. Run `bin/dev`.", truncated: false, bytes: 33 },
                           ownership: { repo_owner: "hackclub", repo_name: "sprig", player_login: "casey", owner_is_player: false, notes: [ "The repository belongs to hackclub, not to the player (casey)." ] },
                           code_range: { base_sha: "base111", head_sha: "head222", compare_url: "https://github.com/hackclub/sprig/compare/base111...head222", files: [ { name: "a.js", status: "added", additions: 10, deletions: 0 } ], notes: [] })
    answer = nil
    stub_method(Ships::CodeRange, :call, ->(*) { code_range }) { stub_method(Ships::RepoOwnership, :call, ->(*) { ownership }) do stub_method(Ships::Readme, :call, ->(*) { readme }) { stub_method(Ships::RepoActivity, :call, ->(*) { activity }) do
      stub_method(Lapse, :timelapses, ->(*, **) { Lapse::Result.new([ { name: "Cows", at: Time.utc(2026, 11, 9, 14).to_f, duration: 60.0, url: "https://lapse.hackclub.com/timelapse/x" } ], true) }) do
        stub_method(Ships::AiCoding, :fetch!, ->(*, **) { nil }) { answer = yield }
      end
    end } end }
    answer
  end

  test "no token, a bad token, a revoked token and a non-staff member's token are all not found, and write no audit row" do
    teen_token, = AdminToken.generate!(user: @teen, name: "mine")
    [ nil, "btat_nope", "btat_#{SecureRandom.urlsafe_base64(32)}", teen_token ].each do |token|
      mcp_post(token, "ping")
      assert_response :not_found, token.inspect
    end
    @record.revoke!
    mcp_post(@token, "ping")
    assert_response :not_found
    assert_not AdminAuditEvent.exists?(action: "mcp_tool_called")
  end

  test "a token stops working when its owner is no longer staff, and the session cookie does nothing" do
    mcp_post(@token, "ping")
    assert_response :success
    assert_not_nil @record.reload.last_used_at

    ENV["ADMIN_HCA_UIDS"] = ""
    mcp_post(@token, "ping")
    assert_response :not_found

    as_admin(@staff)
    mcp_post(nil, "ping")
    assert_response :not_found
  end

  test "GET and DELETE need a token, then answer 405; a large body is 413; too many calls are 429" do
    get admin_mcp_path
    assert_response :not_found
    get admin_mcp_path, headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :method_not_allowed
    assert_equal "POST", response.headers["Allow"]
    delete admin_mcp_path, headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :method_not_allowed

    post admin_mcp_path, params: "x" * (Admin::McpController::MAX_BODY + 1), headers: { "Authorization" => "Bearer #{@token}", "Content-Type" => "application/json" }
    assert_response :content_too_large

    store = ActiveSupport::Cache::MemoryStore.new
    stub_method(Rails, :cache, -> { store }) do
      Admin::McpController::REQUESTS_PER_MINUTE.times { store.increment("admin_mcp/#{@record.id}/#{Time.current.to_i / 60}", 1) || store.write("admin_mcp/#{@record.id}/#{Time.current.to_i / 60}", 1) }
      mcp_post(@token, "ping")
    end
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "initialize names the server and its rules, and tools/list offers every tool with the write tools marked" do
    mcp_post(@token, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1" } })
    result = response.parsed_body["result"]
    assert_equal "battletown", result.dig("serverInfo", "name")
    assert_match(/teenagers: share only what the task needs/, result["instructions"])
    assert_match(/No tool decides a ship/, result["instructions"])

    mcp_post(@token, "tools/list")
    tools = response.parsed_body.dig("result", "tools").index_by { it["name"] }
    assert_equal TOOLS, tools.keys.sort
    tools.each do |name, tool|
      write = WRITES.include?(name)
      assert_equal write, tool["description"].start_with?("Changes real data: confirm with the human first."), name
      assert_equal !write, tool.dig("annotations", "readOnlyHint"), name
    end
    assert_empty tools.keys.grep(/approve|reject|verdict|changes/), "no tool decides a ship"
  end

  test "a call is audited before the tool runs, with ids and no text, and its answer is fenced with a new boundary each time" do
    seen = nil
    stub_method(AdminMcp::Tools::People::FindPeople, :run, ->(_args, _caller) { seen = AdminAuditEvent.newest_first.first; { ok: 1 } }) do
      mcp_tool(@token, "find_people", { q: "casey@example.com", by: "email" })
    end
    assert_equal "mcp_tool_called", seen.action
    assert_equal @staff.id, seen.actor_id
    assert_equal [ "AdminToken", @record.id ], [ seen.subject_type, seen.subject_id ]
    assert_equal({ "tool" => "find_people", "token_id" => @record.id, "searched_by" => "email" }, seen.metadata)
    assert_not_includes AdminAuditEvent.pluck(:metadata).to_json, "casey@example.com"

    first = mcp_content.first["text"][/=== DATA (\h+) ===/, 1]
    mcp_tool(@token, "admin_summary")
    assert_not_equal first, mcp_content.first["text"][/=== DATA (\h+) ===/, 1]

    stub_method(AdminMcp::Tools::Ships::GetShip, :run, ->(*) { {} }) { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    event = AdminAuditEvent.newest_first.first
    assert_equal [ "Ship", @ship.id ], [ event.subject_type, event.subject_id ]
    assert_equal @ship.id, event.metadata["ship_id"]
  end

  test "a tool whose audit row fails does not run" do
    ran = false
    stub_method(AdminAudit, :record!, ->(**) { raise "audit down" }) do
      stub_method(AdminMcp::Tools::Overview::AdminSummary, :run, ->(*) { ran = true }) do
        assert_match(/did not run/, mcp_tool(@token, "admin_summary"))
      end
    end
    assert mcp_error?
    assert_not ran
  end

  test "audit ids keep only the keys a tool declares, and cap a list" do
    assert_equal({ "ship_id" => 4 }, AdminMcp::Tool.audit_ids({ ship_id: 4, user_id: 9, note: "x" }, allowed: %w[ship_id]))
    assert_equal AdminMcp::Tool::MAX_AUDIT_IDS, AdminMcp::Tool.audit_ids({ user_ids: (1..80).to_a })["user_ids"].split(",").size
  end

  test "admin_summary and metrics give the dashboard's numbers" do
    summary = mcp_tool(@token, "admin_summary")
    assert_equal 1, summary.dig("waiting", "ships")
    assert_equal({ "submitted" => 1 }, summary["ships_by_status"])

    %w[people pipeline program].each do |section|
      answer = mcp_tool(@token, "metrics", { section: section })
      assert_not mcp_error?, answer.inspect
      assert_equal section, answer["section"]
      assert answer["data"].is_a?(Hash)
    end
  end

  test "find_people lists names and never contact details; get_person shows them only when asked, and is audited as a view" do
    people = mcp_tool(@token, "find_people", { q: "Casey" })
    row = people["people"].find { it["id"] == @teen.id }
    assert_equal "Casey Teen", row["display_name"]
    assert_not_includes people.to_json, "casey@example.com"
    assert_equal [ @teen.id ], mcp_tool(@token, "find_people", { q: "casey@example.com", by: "email" })["people"].pluck("id")

    person = mcp_tool(@token, "get_person", { user_id: @teen.id })
    assert_equal "Casey Teen", person["display_name"]
    assert_equal [ @project.id ], person["projects"].pluck("id")
    assert_equal [ @ship.id ], person["projects"].first["ships"].pluck("id")
    assert_not person.key?("contact")
    assert_not_includes person.to_json, "U0CASEY"
    assert AdminAuditEvent.exists?(action: "user_viewed", actor_id: @staff.id, subject_type: "User", subject_id: @teen.id)

    contact = mcp_tool(@token, "get_person", { user_id: @teen.id, contact: true })
    assert_equal({ "email" => "casey@example.com", "slack_id" => "U0CASEY", "hca_uid" => @teen.hca_uid }, contact["contact"])
    assert_equal true, AdminAuditEvent.newest_first.find_by(action: "mcp_tool_called").metadata["contact"]

    assert_match(/Not found/, mcp_tool(@token, "get_person", { user_id: 0 }))
  end

  test "find_projects and get_project" do
    found = mcp_tool(@token, "find_projects", { q: "cow" })
    assert_equal [ @project.id ], found["projects"].pluck("id")
    assert_equal 2.0, found["projects"].first["coded_hours"]
    assert_equal 0, mcp_tool(@token, "find_projects", { q: "zebra" })["total"]

    project = mcp_tool(@token, "get_project", { project_id: @project.id })
    assert_equal [ "space-farm" ], project["hackatime_projects"]
    assert_equal [ @ship.id ], project["ships"].pluck("id")
  end

  test "find_ships lists the queue, never a draft" do
    draft_project = make_project(@teen, name: "Draft thing", hackatime: "draft-thing")
    code(@teen, Date.new(2026, 11, 9), HOUR, hackatime: "draft-thing")
    submit_ship(draft_project, submit: false)

    queue = mcp_tool(@token, "find_ships")
    assert_equal [ @ship.id ], queue["ships"].pluck("id")
    assert_equal "Casey Teen", queue["ships"].first.dig("user", "display_name")
    assert_equal [ @ship.id ], mcp_tool(@token, "find_ships", { status: "all" })["ships"].pluck("id")
  end

  test "get_ship gives everything the review page shows, the whole checklist included" do
    Flipper.enable(:quests)
    quest = Quest.new(starts_on: Date.new(2026, 11, 9), title: "Add a duck", description: "Ducks.").tap { it.save!(validate: false) }
    ShipQuest.create!(ship: @ship, quest: quest, user: @teen, note: "The duck is in level 2.")

    ship = with_review_sources { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_not mcp_error?, ship.inspect
    assert_equal "Built the cow physics.", ship.dig("submission", "description")
    assert_equal "https://play.example.com/cows", ship.dig("submission", "demo_url")
    assert_equal ShipsTestSupport::REPO, ship.dig("submission", "repo_url")
    assert_equal "Casey Teen", ship.dig("player", "display_name")
    assert_equal 2.0, ship.dig("hours", "coded")
    assert_equal({ "2026-11-09" => 2.0 }, ship.dig("hours", "per_day"))
    assert_equal 1234, ship.dig("repository", "readme_bytes")
    assert_equal "Add cows", ship.dig("repository", "commits", 0, "message")
    assert_equal 0.5, ship.dig("repository", "commits", 0, "coded_hours_before")
    assert_equal "# Cows\n\nA cow game. Run `bin/dev`.", ship.dig("repository", "readme", "text"), "the README's own words, not only its size"
    assert_equal false, ship.dig("repository", "readme", "truncated")
    assert_equal false, ship.dig("repository", "ownership", "owner_is_player"), "a repository someone else owns is plain"
    assert_match(/belongs to hackclub/, ship.dig("repository", "ownership", "notes", 0))
    assert_equal "base111", ship.dig("code_range", "base_sha")
    assert_equal "a.js", ship.dig("code_range", "files", 0, "name")
    assert_equal true, ship.dig("hackatime", "spans_known")
    assert_match(/Not fetched/, ship.dig("hackatime", "per_file", "unavailable"), "never implies per-file activity was checked")
    checks_by_key = ship["checklist"].index_by { it["key"] }
    assert_equal "none", checks_by_key.dig("demo", "evidence_available", "coverage")
    assert_includes checks_by_key.dig("readme", "evidence_available", "in_get_ship"), "repository.readme.text"
    assert ship["checklist"].all? { it.dig("evidence_available", "coverage").in?(%w[full partial none]) }
    assert_not ship["checklist"].any? { it.dig("evidence_available", "outside_the_mcp") == [ AdminMcp::CheckEvidence::UNKNOWN.outside.first ] }, "every check on the page has an evidence note"
    assert_equal "Cows", ship.dig("lapse_recordings", 0, "name")
    assert_equal true, ship.dig("lapse_checked")
    assert_equal "The duck is in level 2.", ship.dig("quests", 0, "player_note")

    checks = ship["checklist"].index_by { it["key"] }
    expected = Ships::ReviewContext.new(@ship).checklist.map(&:key)
    assert_equal expected, ship["checklist"].pluck("key"), "the same checks, in the page's order"
    assert_includes expected, "quest_#{quest.id}"
    assert_equal "Fix your playable link so it opens and runs for anyone", checks.dig("demo", "fail_todo")
    assert_equal true, checks.dig("name", "required")
    assert_equal "yes", checks.dig("public_repo", "auto_answer"), "the page answers it from the repository"
    assert_equal({ "screenshots" => [] }, ship.slice("screenshots"))
    assert_not_includes ship.to_json, "casey@example.com"

    unknown = ACTIVITY.merge(spans: nil, uncommitted: nil, commits: [ ACTIVITY[:commits].first.except(:seconds) ])
    ship = with_review_sources(unknown) { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_nil ship.dig("repository", "uncommitted_hours"), "Hackatime could not say"
    assert_equal false, ship.dig("hackatime", "spans_known")
    assert_match(/would not say/, ship.dig("hackatime", "spans_unavailable"))
    assert_nil ship.dig("repository", "commits", 0, "coded_hours_before")
  end

  test "get_ship has no fraud entry with the flag off, and asks for nothing" do
    connect_hackatime(@teen)
    ship = with_review_sources { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_not ship.key?("fraud")
    assert_nil Rails.cache.read(Ships::FraudCheck.cache_key(@ship.reload, "4321", @ship.hackatime_projects.first))
  end

  test "get_ship gives Fraudy's answer per project with the flag on" do
    connect_hackatime(@teen)
    project = @ship.hackatime_projects.first
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      Ships::FraudCheck.run(@ship, client: FakeClient.new(scored), lookup: ->(_) { nil })
      ship = with_review_sources { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
      fraud = ship["fraud"]
      assert_equal false, fraud["pending"]
      assert_equal "From Fraudy. Unusual is not proof: the reviewer still decides. If pending is true, read the ship again in a minute.", fraud["note"]
      assert_equal [ { "project" => project, "state" => "scored", "level" => "Suspicious", "human_hours" => 10.0, "ai_hours" => 3.0, "counted_hours" => 8.67,
                       "fraudy_url" => Fraudy.url_for("4321", project) } ], fraud["projects"]
      assert_not_includes ship.to_json, FraudyHelper::TOKEN
    end
  end

  test "get_ship while Fraudy is still being asked says pending, and asks once without waiting" do
    connect_hackatime(@teen)
    with_feature(:fraud_check) do
      ship = with_review_sources { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
      assert_equal true, ship.dig("fraud", "pending")
      assert_equal [ "pending" ], ship.dig("fraud", "projects").pluck("state")
      assert_nil ship.dig("fraud", "projects", 0, "level")
    end
  end

  test "get_ship works out the longest stretch and idle gap from the Hackatime spans" do
    base = Time.utc(2026, 11, 9, 9).to_f
    spans = [ [ base, base + 3600 ], [ base + 3600 + 4 * 3600, base + 3600 + 4 * 3600 + 7200 ] ]
    ship = with_review_sources(ACTIVITY.merge(spans: spans)) { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_equal 2, ship.dig("hackatime", "span_count")
    assert_equal 2.0, ship.dig("hackatime", "longest_span_hours")
    assert_equal 4.0, ship.dig("hackatime", "longest_gap_hours")
  end

  test "get_ship says a README it could not fetch, and a cut one, instead of guessing" do
    ship = with_review_sources(readme: { error: "The repository has no README." }) { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_equal({ "error" => "The repository has no README." }, ship.dig("repository", "readme"))
    ship = with_review_sources(readme: { text: "x" * 20_000, truncated: true, bytes: 50_000 }) { mcp_tool(@token, "get_ship", { ship_id: @ship.id }) }
    assert_equal true, ship.dig("repository", "readme", "truncated")
    assert_equal 20_000, ship.dig("repository", "readme", "text").length
  end

  test "get_ship_screenshot sends the picture the review page shows" do
    Flipper.enable(:ship_screenshots)
    bytes = "RIFF\x00\x00\x00\x00WEBPVP8 ".b
    ShipImage.create!(ship: @ship, user: @teen, position: 1, content: bytes, byte_size: bytes.bytesize, width: 8, height: 6, sha256: Digest::SHA256.hexdigest(bytes))

    answer = mcp_tool(@token, "get_ship_screenshot", { ship_id: @ship.id, position: 1 })
    assert_equal 1, answer["position"]
    image = mcp_content.second
    assert_equal "image", image["type"]
    assert_equal "image/webp", image["mimeType"]
    assert_equal bytes, Base64.strict_decode64(image["data"])

    assert_match(/Not found/, mcp_tool(@token, "get_ship_screenshot", { ship_id: @ship.id, position: 2 }))
  end

  test "prereview_ship fills the review draft with suggestions, keeps a reviewer's answers, is idempotent and is audited" do
    @ship.update_columns(review_draft: { "answers" => { "name" => "no" } })
    args = { ship_id: @ship.id, answers: { name: { answer: "yes", reason: "Looks like a name." }, demo: { answer: "no", reason: "The link 404s." } },
             todos: [ "Fix your playable link so it opens and runs for anyone" ], technical_features: "Cow physics with a custom solver." }

    answer = mcp_tool(@token, "prereview_ship", args)
    assert_not mcp_error?, answer.inspect
    assert_equal %w[demo], answer["suggested"]
    assert_equal %w[name], answer["answered_by_reviewer"]
    assert_equal "saved", answer["todos"]
    draft = @ship.reload.review_draft
    assert_equal({ "name" => "no" }, draft["answers"])
    assert_equal({ "demo" => "no" }, draft["suggested"])
    assert_equal "The link 404s.", draft.dig("reasons", "demo")
    assert_equal "claude", draft["suggested_by"]
    assert_equal "- Fix your playable link so it opens and runs for anyone", draft["note"]
    assert_equal "submitted", @ship.status, "nothing is decided"
    event = AdminAuditEvent.find_by!(action: "ship_prereviewed")
    assert_equal [ "Ship", @ship.id, @staff.id ], [ event.subject_type, event.subject_id, event.actor_id ]
    assert_equal "demo", event.metadata["suggested"]

    again = mcp_tool(@token, "prereview_ship", args)
    assert_equal %w[demo], again["unchanged"]
    assert_equal 1, AdminAuditEvent.where(action: "ship_prereviewed").count, "nothing changed, so no second row"
  end

  test "prereview_ship can suggest next-time to-dos for an approval, which land in the draft's own field" do
    answer = mcp_tool(@token, "prereview_ship", { ship_id: @ship.id, next_time_todos: [ "Upload a new screenshot of what this ship added next time" ] })
    assert_not mcp_error?, answer.inspect
    assert_equal "saved", answer["next_time_todos"]
    draft = @ship.reload.review_draft
    assert_equal "- Upload a new screenshot of what this ship added next time", draft["next_time_todos"]
    assert_nil draft["note"], "the Changes needed note is untouched"
  end

  test "prereview_ship refuses a ship that is not waiting, the caller's own ship and a bad answer" do
    assert_match(/not one of/, mcp_tool(@token, "prereview_ship", { ship_id: @ship.id, answers: { name: { answer: "maybe" } } }))

    own = make_project(@staff, name: "Mine", hackatime: "mine")
    code(@staff, Date.new(2026, 11, 9), HOUR, hackatime: "mine")
    mine = submit_ship(own)
    assert_match(/your own ship/, mcp_tool(@token, "prereview_ship", { ship_id: mine.id, answers: { name: { answer: "yes" } } }))

    @ship.update_columns(status: "withdrawn")
    assert_match(/not waiting for review/, mcp_tool(@token, "prereview_ship", { ship_id: @ship.id, answers: { name: { answer: "yes" } } }))
    assert_not AdminAuditEvent.exists?(action: "ship_prereviewed")
  end

  test "set_reviewer_ai and set_reviewer_figures change the limits through Ships::AiCoding, audited as the page does" do
    answer = mcp_tool(@token, "set_reviewer_ai", { ship_id: @ship.id, hours: "1", reason: "The physics file reads as generated." })
    assert_not mcp_error?, answer.inspect
    assert_equal 1.0, @ship.reload.reviewer_ai_hours.to_f
    assert_equal 1.0, answer.dig("limits", "ai_coding")
    assert AdminAuditEvent.exists?(action: "ship_ai_coding_set", subject_type: "Ship", subject_id: @ship.id)

    figures = mcp_tool(@token, "set_reviewer_figures", { ship_id: @ship.id, ai_hours: 0.5, art_hours: 0.25 })
    assert_not mcp_error?, figures.inspect
    assert_equal [ 0.5, 0.25 ], [ @ship.reload.reviewer_ai_hours.to_f, @ship.reviewer_art_hours.to_f ]
    assert AdminAuditEvent.exists?(action: "ship_figures_set", subject_type: "Ship", subject_id: @ship.id)
  end

  test "list_orders shows no address, and mark_order_shipped goes through Orders::Ship" do
    order = Order.create!(user: @teen, prize_key: "sticker_pack", prize_name: "Sticker pack", coins: 20, kind: "purchase", idempotency_key: "mcp-test")
    listed = mcp_tool(@token, "list_orders", { status: "requested" })
    assert_equal [ order.id ], listed["orders"].pluck("id")
    assert_not listed["orders"].first.key?("address")

    assert_match(/address/i, mcp_tool(@token, "mark_order_shipped", { order_id: order.id }))
    assert_equal "requested", order.reload.status

    calls = stub_method(Orders::Ship, :call, ->(**) { Data.define(:changed?).new(changed?: true) }) do
      mcp_tool(@token, "mark_order_shipped", { order_id: order.id, note: "Sent", tracking: { carrier: "usps", number: "9400 1" } })
    end
    kwargs = calls.first.last
    assert_equal [ order, @staff, :staff, "Sent", { "carrier" => "usps", "number" => "9400 1" } ], kwargs.values_at(:order, :by, :as, :note, :tracking)
  end

  test "list_quests and audit_log" do
    quest = Quest.new(starts_on: AdminClock.today, title: "Add a duck", description: "Ducks.").tap { it.save!(validate: false) }
    quests = mcp_tool(@token, "list_quests")
    assert_equal [ quest.id ], quests["quests"].pluck("id")
    assert_match(/not a date/, mcp_tool(@token, "list_quests", { from: "2026-13-40" }))

    log = mcp_tool(@token, "audit_log", { action: "mcp_tool_called" })
    assert_operator log["total"], :>=, 2
    assert_equal "mcp_tool_called", log["events"].first["action"]
  end

  test "describe_schema, query_sql and funnel read the insights views only" do
    schema = mcp_tool(@token, "describe_schema")
    assert_includes schema["views"].pluck("name"), "ships"

    answer = mcp_tool(@token, "query_sql", { sql: "select count(*) as n from ships" })
    assert_not mcp_error?, answer.inspect
    assert_equal [ "n" ], answer["columns"]
    capped = mcp_tool(@token, "query_sql", { sql: "select generate_series(1, 1000) as n", max_rows: 3 })
    assert_equal [ 3, true ], capped.values_at("row_count", "truncated")
    assert_match(/<5000 characters>/, mcp_tool(@token, "query_sql", { sql: "select repeat('x', 5000) as t" })["rows"].first.first)
    assert_match(/larger than/, mcp_tool(@token, "query_sql", { sql: "select repeat('x', 300000) as t" }))
    assert_match(/not public/, mcp_tool(@token, "query_sql", { sql: "select email from public.users" }))
    assert_match(/not insights_private/, mcp_tool(@token, "query_sql", { sql: "select * from insights_private.people" }))
    assert_match(/data-modifying|PostgreSQL refused/, mcp_tool(@token, "query_sql", { sql: "with d as (delete from orders returning id) select * from d" }))
    assert_equal "public", ActiveRecord::Base.connection.select_value("select current_schema()"), "the settings end with the query"
    assert_equal "off", ActiveRecord::Base.connection.select_value("show transaction_read_only")

    sql = "select 1 as secret_looking_column"
    mcp_tool(@token, "query_sql", { sql: sql })
    metadata = AdminAuditEvent.newest_first.find_by(action: "mcp_tool_called").metadata
    assert_equal [ AdminMcp::Tools::Analytics::QuerySql.fingerprint(sql), sql.length ], metadata.values_at("sql_hash", "sql_length")
    assert_not_includes metadata.to_json, "secret_looking_column"

    assert_equal ParticipantFunnel.run.as_json, mcp_tool(@token, "funnel")
  end

  test "the review page lists the same checks as get_ship, carries the pre-review to the page, and its autosave keeps the suggestions it was not told to drop" do
    mcp_tool(@token, "prereview_ship", { ship_id: @ship.id, answers: { name: { answer: "yes", reason: "A first and last name." }, demo: { answer: "no", reason: "The link 404s." } },
                                          todos: [ "Fix your playable link" ], technical_features: "A cow solver." })
    as_admin(@staff)
    with_review_sources { get "/admin/ships/#{@ship.id}" }
    assert_response :success
    page = Nokogiri::HTML(response.body)
    assert_equal Ships::ReviewContext.new(@ship).checklist.map(&:key), page.css("[data-review-checklist-target='item']").map { it["data-key"] }
    draft = JSON.parse(page.at_css("[data-review-checklist-draft-value]")["data-review-checklist-draft-value"])
    assert_equal({ "name" => "yes", "demo" => "no" }, draft["suggested"])
    assert_equal "The link 404s.", draft.dig("reasons", "demo")
    assert_equal "- Fix your playable link", draft["note"]
    assert_equal "A cow solver.", draft["technical_features"]

    patch draft_admin_ship_path(@ship), params: { answers: { demo: "yes" }, note: draft["note"], technical_features: draft["technical_features"], dismissed: [ "name" ], base: @ship.reload.review_draft_updated_at.iso8601 }, as: :json
    assert_response :success
    saved = @ship.reload.review_draft
    assert_equal({ "demo" => "yes" }, saved["answers"])
    assert_nil saved["suggested"], "demo was answered and name taken back"
    assert_equal "A cow solver.", saved["technical_features"]
  end
end
