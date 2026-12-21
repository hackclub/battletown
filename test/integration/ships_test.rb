require "test_helper"
require_relative "../support/ships_test_support"

class ShipsTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  HOURS_NOW = Time.utc(2026, 11, 10, 12)

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    @other_user = users(:new_user)
    @other_user.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @theirs = make_project(@other_user, name: "Secret Plans", hackatime: "secret-hackatime")
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def three_hours = (7..9).each { |day| code(@user, D[day], HOUR) }

  # The ship form as a browser sends it: the ship's own words, and the project's details (links, and the tutorial answer: "no, my own idea" unless told).
  def ship_params(description: "Built the cow physics.", made_it_own: nil, repo_url: REPO, demo_url: "https://play.example.com/farm", based_on_tutorial: "false", tutorial_url: nil, action: "submit")
    { ship: { description: description, made_it_own: made_it_own }.compact,
      project: { repo_url: repo_url, demo_url: demo_url, based_on_tutorial: based_on_tutorial, tutorial_url: tutorial_url }.compact, ship_action: action }
  end

  # --- autosave and the form's ticks ---

  test "the autosave saves a draft and answers JSON, the second one updates the same draft" do
    three_hours
    sign_in_as @user
    post project_ships_path(@project), params: ship_params(action: "draft").merge(autosave: "1"), as: :json
    assert_response :success
    first = response.parsed_body
    assert first["ok"]
    ship = Ship.find(first["ship_id"])
    assert ship.status_draft?
    assert_equal edit_ship_path(ship), first["edit_path"]
    patch first["update_path"], params: ship_params(description: "More words.", action: "draft").merge(autosave: "1", confirm: { readme: "1", playable: "0", shots: "0" })
    assert_response :success
    assert_equal "More words.", ship.reload.description
    assert_equal({ "shots" => false, "readme" => true, "playable" => false }, ship.confirmations)
  end

  test "a post the autosave cannot save answers 422 with words, not a page" do
    three_hours
    sign_in_as @user
    post project_ships_path(@project), params: ship_params(repo_url: "https://example.com/not-github", action: "draft").merge(autosave: "1")
    assert_response :unprocessable_content
    assert_equal false, response.parsed_body["ok"]
    assert response.parsed_body["errors"].any?
  end

  test "sending a ship needs the form's boxes ticked when the form sent them" do
    three_hours
    sign_in_as @user
    assert_no_difference "Ship.count" do
      post project_ships_path(@project), params: ship_params.merge(confirm: { readme: "1", playable: "0" })
    end
    assert_response :unprocessable_content
    assert_select ".alert, .form-errors, [role=alert]", /The playable link is updated/
    assert_difference "Ship.count", 1 do
      post project_ships_path(@project), params: ship_params.merge(confirm: { readme: "1", playable: "1" })
    end
  end

  test "sending a ship without the confirmations param is refused: an old open tab cannot skip the ticks" do
    three_hours
    sign_in_as @user
    without_ship_ticks do
      assert_no_difference "Ship.count" do
        post project_ships_path(@project), params: ship_params
      end
      assert_response :unprocessable_content
      assert_select ".alert, .form-errors, [role=alert]", /My README says how to run it/
      assert_select ".alert, .form-errors, [role=alert]", /The playable link is updated/
    end
    assert_difference "Ship.count", 1 do
      post project_ships_path(@project), params: ship_params
    end
  end

  test "an empty or half-sent confirm param is refused the same way, and a draft or autosave needs none" do
    three_hours
    sign_in_as @user
    without_ship_ticks do
      assert_no_difference "Ship.count" do
        post project_ships_path(@project), params: ship_params.merge(confirm: {})
      end
      assert_response :unprocessable_content
      assert_select ".alert, .form-errors, [role=alert]", /My README says how to run it/
      assert_difference "Ship.count", 1 do
        post project_ships_path(@project), params: ship_params(action: "draft").merge(autosave: "1")
      end
      assert_response :success
    end
  end

  # --- access ---

  test "signed-out visitors are sent home from every ships route" do
    ship = (three_hours && submit_ship(@project))
    get "/ships"
    assert_redirected_to root_path
    get new_project_ship_path(@project)
    assert_redirected_to root_path
    post project_ships_path(@project), params: ship_params
    assert_redirected_to root_path
    get ship_path(ship)
    assert_redirected_to root_path
    patch withdraw_ship_path(ship)
    assert_redirected_to root_path
    assert_equal "submitted", ship.reload.status
  end

  test "users who have not finished onboarding are sent to onboarding" do
    sign_in_as users(:new_user).tap { |user| user.update_columns(onboarded_at: nil) }
    get "/ships"
    assert_redirected_to onboarding_path
  end

  # There is no ships list any more: the old address sends people to the projects page, where each project shows its ships.
  test "the removed ships list sends people to the projects page and is not swallowed by the referral catch-all" do
    sign_in_as @user
    get "/ships"
    assert_response :found
    assert_redirected_to "/projects"
    follow_redirect!
    assert_response :success
    assert_select "h1", "Your projects"
    get "/ships.json"
    assert_response :not_found
    assert_raises(NameError) { ships_path }
  end

  test "someone else's project and ships are a 404" do
    three_hours
    submit_ship(@project)
    code(@other_user, D[9], HOUR, hackatime: "secret-hackatime")
    theirs = submit_ship(@theirs, description: "PRIVATE-DESCRIPTION-XYZ")
    sign_in_as @user

    get new_project_ship_path(@theirs)
    assert_response :not_found
    post project_ships_path(@theirs), params: ship_params
    assert_response :not_found
    [ ship_path(theirs), edit_ship_path(theirs) ].each do |path|
      get path
      assert_response :not_found
      assert_not_includes response.body, "PRIVATE-DESCRIPTION-XYZ"
    end
    patch ship_path(theirs), params: ship_params
    assert_response :not_found
    patch withdraw_ship_path(theirs)
    assert_response :not_found
    assert_equal "submitted", theirs.reload.status

    get edit_project_path(@project)
    assert_select ".project__ships-latest", 1
    assert_not_includes response.body, "Secret Plans"
    assert_not_includes response.body, "/ships/#{theirs.id}\""
    get projects_path
    assert_not_includes response.body, "Secret Plans"
    assert_not_includes response.body, "/ships/#{theirs.id}\""
    get edit_project_path(@theirs)
    assert_response :not_found
  end

  # --- the form ---

  test "a project row has a Ship action" do
    three_hours
    @project.update!(repo_url: REPO)
    sign_in_as @user
    get projects_path
    assert_select "a[href=?]", new_project_ship_path(@project), text: "Ship"
  end

  test "the footer account links have no Ships link on any signed-in page" do
    three_hours
    ship = submit_ship(@project)
    sign_in_as @user
    [ dashboard_path, projects_path, shop_path, ship_path(ship) ].each do |path|
      get path
      assert_response :success
      assert_select "nav[aria-label='Your account'] a", { text: "Ships", count: 0 }, path
      assert_select "nav a[href='/ships']", 0, path
    end
  end

  test "a project with no linked Hackatime project asks to link one, with the project's details to fill in instead of a ship form" do
    loose = make_project(@user, name: "Loose", hackatime: nil)
    sign_in_as @user
    get new_project_ship_path(loose)
    assert_response :success
    assert_select "a[href='#project-details']", text: /Link a Hackatime project/
    assert_select "form.ship-form", 0
    assert_select "form.details-form[action=?]", project_ships_path(loose) do
      assert_select "input[name=ship_action][value=details]", 1
      assert_select "input[name='project[name]'][value=Loose]", 1
      assert_select "input[name='project[repo_url]']:not([required])", 1
      assert_select "button", text: "Save details"
    end
    assert_select ".ship-window", text: /Link a Hackatime project first/
  end

  test "a linked project with a short window still shows the ship form: there is no minimum" do
    code(@user, D[9], 1800)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select ".ship-line", text: /0\.5 hours/
    assert_select "form.ship-form", 1
  end

  test "a linked project with no hours says to keep coding" do
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-window", text: /Keep coding/
    assert_select "form.ship-form", 0
  end

  test "the form says how many hours are ready, explains the rule and defaults the links from the project" do
    @project.update!(repo_url: REPO, demo_url: "https://play.example.com/farm")
    three_hours
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select ".ship-line", text: /3 hours · Not sent yet/
    assert_select ".ship-side__hours", "3 hours"
    assert_select ".ship-window", 0, "no hours card and no progress bar once there is a form"
    assert_select "progress", 0
    assert_select ".ship-side button[name=ship_action][value=submit][disabled]", /Submit 3 hours for review/
    assert_select "button[name=ship_action][value=draft]", 0, "the form saves itself: no Save draft button"
    assert_select "textarea[name='ship[description]']"
    assert_select "input[name='project[repo_url]'][value=?]", REPO
    assert_select "input[name='project[demo_url]'][value=?]", "https://play.example.com/farm"
    assert_select "input[name='ship[repo_url]'], input[name='ship[demo_url]']", 0, "the links belong to the project: one field each"
    assert_select ".ship-item--code", 1
  end

  test "after a ship the form says hours since the last ship" do
    three_hours
    first = submit_ship(@project)
    first.update_columns(status: "approved", approved_seconds: 3 * HOUR, reviewed_at: Time.current)
    code(@user, D[10], 2 * HOUR)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-line", text: /ship 2 · 2 hours/
  end

  test "the form has no coin-rate rule line, and from 4 hours the warning box says how long is left" do
    code(@user, D[1], 4 * HOUR)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "li", text: /coins an hour/, count: 0
    assert_select "#ship-deflation-note.alert[data-variant=warning]", text: "Ship within 1h more coding."
  end

  test "from 5 hours the form shows the Ship now warning in the site's warning style, outside the collapsed rules" do
    code(@user, D[1], 3 * HOUR)
    code(@user, D[2], 2 * HOUR)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-sheet > p#ship-deflation-note.alert[data-variant=warning]", text: "Ship now! You've coded 5h on this project. From 10h each hour earns less."
  end

  test "a first ship's form says what an hour earns once its own fall has started" do
    (1..4).each { |day| code(@user, D[day], 3 * HOUR) } # 12 hours: past the fall (10h to 11h)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "#ship-deflation-note", text: /Ship now! You've coded 12h on this project\. Each extra hour earns only 8 coins\./
    assert_select ".ship-hint", text: "You're at 8 coins an hour now. Ship to reset to 10."
  end

  # The form's "about N coins" is the payout's own maths (Coins::ShipPayout) at the plain rate, before any streak bonus: it never promises more than the ship pays.
  def coins_line = css_select(".ship-coins").first.text.squish

  def second_ship_window(hours_by_day)
    code(@user, D[1], HOUR)
    first = submit_ship(@project)
    first.update_columns(status: "approved", approved_seconds: HOUR, reviewed_at: Time.current)
    hours_by_day.each { |day, hours| code(@user, D[day], hours * HOUR) }
  end

  test "the form does not talk about the lower rate past the threshold, and its coins line is the one number" do
    (1..3).each { |day| code(@user, D[day], 3 * HOUR) }
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "p.ship-rate", 0
    assert_select ".ship-coins", /about \d+ coins/
  end

  test "coins line: a later ship under 5 hours is the plain rate" do
    second_ship_window(2 => 4)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_match(/about 40 coins/, coins_line)
  end

  test "coins line: a later ship past 5 hours counts the gradient, so it is lower than the plain rate" do
    second_ship_window(2 => 4, 3 => 3) # 7h: 5h at 10, one easing hour averaging 9, one at 8
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_match(/about 67 coins/, coins_line)
  end

  test "coins line: a project's first ship stays at the plain rate past 5 hours" do
    code(@user, D[2], 4 * HOUR)
    code(@user, D[3], 3 * HOUR)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_match(/about 70 coins/, coins_line)
  end

  test "coins line: time coded before the gradient's cutoff is never marked down" do
    second_ship_window(2 => 4, 3 => 3)
    config = Game::Config.current.with(deflation_from: Time.utc(2026, 12, 1))
    sign_in_as @user
    stub_method(Game::Config, :current, ->(*) { config }) { get new_project_ship_path(@project) }
    assert_match(/about 70 coins/, coins_line)
  end

  test "the ship form says review may deflate time and the reviewer decides" do
    three_hours
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-review-note", text: "Review may deflate your time. All final decisions about your project are up to the reviewer."
  end


  test "an unverified user is told they can ship and that coins unlock after verifying, with the verify link" do
    three_hours
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-lock", text: /coins stay locked until you verify/
    assert_select ".ship-lock a[href='https://auth.hackclub.com']"
    @user.update_columns(verification_status: "verified")
    get new_project_ship_path(@project)
    assert_select ".ship-lock", 0
  end

  # --- submitting ---

  test "submitting creates a waiting ship and the project then cannot open a second one" do
    three_hours
    sign_in_as @user
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: ship_params
    end
    ship = Ship.last
    assert_redirected_to dashboard_path
    assert_equal "submitted", ship.status
    assert_equal 3 * HOUR, ship.coded_seconds
    follow_redirect!
    assert_select ".toast", text: "Ship sent. Keep coding: your next hours go into your next ship."
    assert_no_match(/usually about|View your ship|Your ship is in/, response.body)
    get ship_path(ship)
    assert_select ".badge", "Waiting for review"
    assert_select "button", text: "Withdraw ship"
    assert_no_match(/usually about/, response.body)

    # A waiting ship does not stop the next one: the form opens, and with no new hours there is nothing to send.
    get new_project_ship_path(@project)
    assert_response :success
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: ship_params
    end
    assert_response :unprocessable_content
  end

  test "a third ship goes out while two wait, and takes only the hours after the second" do
    sign_in_as @user
    ships = [ 7, 9 ].map do |day|
      code(@user, D[day], HOUR)
      post project_ships_path(@project), params: ship_params
      assert_redirected_to dashboard_path
      Ship.order(:id).last
    end
    assert_equal [ "submitted", "submitted" ], ships.map(&:status)
    code(@user, D[11], HOUR)
    get new_project_ship_path(@project)
    assert_response :success
    assert_no_match(/already has two ships/, flash[:notice].to_s)
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: ship_params
    end
    third = Ship.order(:id).last
    assert_redirected_to dashboard_path
    assert_equal "submitted", third.status
    assert_equal HOUR, third.coded_seconds
    assert_operator third.window_start_date, :>, ships.last.window_end_date
    assert_equal 3, Ship.where(project: @project, status: "submitted").count
  end

  test "a form with problems is sent back with friendly messages and what was typed" do
    three_hours
    sign_in_as @user
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: { ship: { description: "", repo_url: "https://example.com/not-github", demo_url: "http://insecure.example" }, ship_action: "submit" }
    end
    assert_response :unprocessable_content
    assert_select ".projects-errors li", text: /Git link should be a link to your repository/
    assert_select ".projects-errors li", text: /Demo link should be a full link/
    assert_select ".projects-errors li", text: /Description needs a few words/
    assert_select "input[name='project[repo_url]'][value=?]", "https://example.com/not-github"
  end

  test "opening the ship form syncs Hackatime first, so time coded since the last sync is on the page" do
    HackatimeConnection.create!(user: @user, hackatime_uid: "77", access_token: "t", scopes: "profile read", connected_at: Time.current, last_synced_at: 3.hours.ago)
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    sign_in_as @user
    synced = []
    stub_method(Hackatime, :source_name, -> { "http" }) do
      stub_method(HackatimeSyncJob, :perform_now, ->(id) { synced << id; code(@user, D[9], 2 * HOUR) }) do
        stub_method(Hackatime::ProjectNames, :for, ->(*, **) { Hackatime::ProjectNames::Result.new(ok: false, names: [], reason: :not_connected) }) do
          get new_project_ship_path(@project)
        end
      end
    end
    assert_equal [ @user.id ], synced
    assert_response :success
    assert_select ".ship-window", text: /No coded time/, count: 0
  ensure
    Rails.cache = original
  end

  test "submitting a project that cannot be shipped is explained, not an error page" do
    sign_in_as @user
    post project_ships_path(@project), params: ship_params
    assert_response :unprocessable_content
    assert_select ".ship-window", text: /No coded time/
    assert_equal 0, Ship.count
  end

  test "a draft can be saved, continued and submitted" do
    three_hours
    sign_in_as @user
    post project_ships_path(@project), params: { ship: { description: "", repo_url: "" }, ship_action: "draft" }
    draft = Ship.last
    assert_equal "draft", draft.status
    assert_redirected_to ship_path(draft)
    follow_redirect!
    assert_select "a[href=?]", edit_ship_path(draft), text: "Continue draft"

    get edit_ship_path(draft)
    assert_response :success
    patch ship_path(draft), params: ship_params(description: "Now with cows")
    assert_redirected_to dashboard_path
    assert_equal "submitted", draft.reload.status
    assert_equal "Now with cows", draft.description

    get edit_ship_path(draft)
    assert_redirected_to ship_path(draft)
  end

  # --- withdraw, rejection, approval ---

  test "withdrawing frees the hours for the next ship" do
    three_hours
    ship = submit_ship(@project)
    sign_in_as @user
    patch withdraw_ship_path(ship)
    assert_redirected_to projects_path
    assert_equal "withdrawn", ship.reload.status
    get new_project_ship_path(@project)
    assert_select ".ship-line", text: /3 hours/
    patch withdraw_ship_path(ship)
    assert_redirected_to ship_path(ship)
  end

  test "a rejected ship shows the reviewer's reason and a fix-and-ship-again path that keeps what was written" do
    three_hours
    ship = submit_ship(@project, description: "First try")
    Ships::RequestChanges.call(ship: ship, reviewer: @other_user, todos: [ "The demo link does not open: please check it" ])
    sign_in_as @user

    get projects_path
    assert_select ".ov-fact", "Changes needed"
    assert_select "a[href=?]", new_project_ship_path(@project, from: ship.id), text: /Fix and ship again/
    get edit_project_path(@project)
    assert_select ".project__ships-latest .badge", "Changes needed"
    card = edit_card
    assert_select card, ".project__ships-todos li", text: /The demo link does not open: please check it/
    assert_select card, "a[href=?]", new_project_ship_path(@project, from: ship.id), text: /Fix and ship again/
    get ship_path(ship)
    assert_select ".ship-result--changes", text: /The demo link does not open: please check it/
    assert_select "a[href=?]", new_project_ship_path(@project, from: ship.id), text: "Fix and ship again"

    get new_project_ship_path(@project, from: ship.id)
    assert_select "textarea[name='ship[description]']", text: /First try/
    post project_ships_path(@project), params: ship_params(description: "Fixed it").merge(notes_done: %w[0 1])
    again = Ship.order(:id).last
    assert_not_equal ship.id, again.id
    assert_equal ship.window_dates, again.window_dates
  end

  test "an approved ship shows the breakdown read from the ledger" do
    three_hours
    ship = submit_ship(@project)
    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 2 * HOUR, reduction_reason: "Fewer hours", now: Time.current) }
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result", text: /2 hours approved/
    assert_select ".ship-result__line", text: /20 base coins \+ \d+ streak bonus coins? = \d+ coins/
    assert_select ".ship-result .projects-hint", text: /You coded 3 hours; the reviewer approved 2 hours/
  end

  test "an approved ship lists what the reviewer asked for next time, only when there is something" do
    three_hours
    ship = submit_ship(@project)
    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 3 * HOUR, approval_message: "so cool!", now: Time.current) }
    sign_in_as @user
    get ship_path(ship)
    assert_select "h3", text: "For next time", count: 0
    ship.update_columns(next_time_todos: [ "Move your playable link to a GitHub release", "Add a <b>README</b>" ])
    get ship_path(ship)
    assert_select ".ship-result h3", "For next time"
    assert_select ".ship-result ul.ship-result__todos li", 2
    assert_select ".ship-result ul.ship-result__todos li", text: "Move your playable link to a GitHub release"
    assert_select ".ship-result__todos b", 0
    assert_select ".ship-result blockquote.ship-result__quote", text: /A reviewer said: .so cool!./
  end

  test "an approved ship shows the reviewer's message, escaped, only when there is one" do
    three_hours
    ship = submit_ship(@project)
    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 3 * HOUR, now: Time.current) }
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result__quote", 0
    ship.update_columns(approval_message: "i love this so much,\ngood work! <b>x</b> & more")
    get ship_path(ship)
    assert_select ".ship-result blockquote.ship-result__quote", text: /A reviewer said: .i love this so much,\s*good work! <b>x<\/b> & more./
    assert_select ".ship-result__quote b", 0
    assert_includes response.body, "&lt;b&gt;x&lt;/b&gt;"
  end

  # --- the ship history on the projects page (there is no ships list) ---

  # The project's own page holds its ship history ("Ships (n)"): the whole page of the last request, as one element to search in.
  def edit_card = css_select("div.edit").first

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # Six ships on one project, oldest first: three turned down, one withdrawn, one approved (2 of the 3 coded hours), one waiting.
  def six_ships
    three_hours
    ships = []
    3.times do
      ships << submit_ship(@project)
      Ships::RequestChanges.call(ship: ships.last, reviewer: @other_user, todos: [ "The demo link does not open" ])
    end
    ships << submit_ship(@project)
    Ships::Withdraw.call(ship: ships.last)
    ships << submit_ship(@project)
    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ships.last, reviewer: @other_user, approved_seconds: 2 * HOUR, reduction_reason: "Fewer hours", now: Time.current) }
    code(@user, D[10], 2 * HOUR)
    ships << submit_ship(@project)
    ships.each_with_index { |ship, index| ship.update_columns(created_at: Time.utc(2026, 11, 10, 12) + index.hours, submitted_at: Time.utc(2026, 11, 10, 12) + index.hours) }
    ships
  end

  test "each project card shows its latest ship's status with a link, the ship count and the newest five ships" do
    ships = six_ships
    code(@other_user, D[9], HOUR, hackatime: "secret-hackatime")
    theirs = submit_ship(@theirs, description: "PRIVATE-DESCRIPTION-XYZ")
    empty = make_project(@user, name: "Fresh Idea", hackatime: "fresh-idea")
    sign_in_as @user
    get projects_path
    assert_response :success
    assert_not_includes response.body, ship_path(theirs)

    get edit_project_path(@project)
    assert_response :success

    card = edit_card
    assert_select card, ".project__ships-latest .badge", "Waiting for review"
    assert_select card, ".project__ships-latest a[href=?]", ship_path(ships.last)
    assert_select card, "details.edit-fold > summary .edit-summary__text", "Ships (6)"
    assert_select card, ".project__ships-list li", 5
    rows = card.css(".project__ships-list li")
    assert_equal [ "Waiting for review", "Approved", "Withdrawn", "Changes needed", "Changes needed" ], rows.map { |row| row.at_css(".badge").text }
    assert_equal ships.last(5).reverse.map { |ship| ship_path(ship) }, rows.map { |row| row.at_css("a")["href"] }
    assert_not_includes card.to_s, ship_path(ships.first), "the oldest ship is past the five shown"
    assert_equal [ "2 hours", "2 hours", "3 hours", "3 hours", "3 hours" ], rows.map { |row| row.at_css(".project__ships-hours").text }, "approved shows what was approved, the rest what was coded"
    assert_match(/Nov 10\b/, rows.first.at_css("a").text)
    assert_select card, ".project__ships-more", "The newest 5 of 6."

    get edit_project_path(empty)
    assert_select ".project__ships", 0, "a project with no ships has no ship history on its page"
    get projects_path

    assert_not_includes response.body, "Secret Plans"
    assert_not_includes response.body, ship_path(theirs)
    assert_not_includes response.body, "PRIVATE-DESCRIPTION-XYZ"
    assert_equal 0, empty.ships.count
  end

  test "the card offers the fix only while the rejected ship is the latest, and escapes the project name" do
    three_hours
    ship = submit_ship(@project)
    Ships::RequestChanges.call(ship: ship, reviewer: @other_user, todos: [ "x" * 300 ])
    @project.update!(name: "<b>Bold</b> Farm")
    sign_in_as @user

    get edit_project_path(@project)
    card = edit_card
    assert_select card, ".project__ships-fix a[href=?]", new_project_ship_path(@project, from: ship.id), 1
    assert_select card, ".project__ships-todos li", text: /x{300}/ # every to-do shown whole, not cut to a line
    assert_select card, ".project__ships-fix .visually-hidden", text: /ship of <b>Bold<\/b> Farm/
    assert_select card, "b", 0, "the name is escaped, not rendered as markup"

    again = submit_ship(@project, description: "Fixed it")
    get edit_project_path(@project)
    assert_select edit_card, ".project__ships-fix", 0
    assert_select edit_card, ".project__ships-latest .badge", "Waiting for review"
    assert_select edit_card, "a[href=?]", ship_path(again)
  end

  test "an unverified user with an approved ship sees the unlock note on the projects page, a verified one or one with no approval does not" do
    three_hours
    ship = submit_ship(@project)
    sign_in_as @user
    get projects_path
    assert_select ".ship-note", 0

    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 3 * HOUR, reduction_reason: "Fewer hours", now: Time.current) }
    get projects_path
    assert_select ".verify-line", text: /Coins locked until you verify your identity/
    assert_select ".verify-line form[action='/auth/hack_club'] input[name=return_to][value='#{projects_path}']", 1

    @user.update_columns(verification_status: "verified")
    get projects_path
    assert_select ".ship-note", 0
  end

  test "a project with one ship says so without a more-ships note, and a withdrawn ship keeps its history" do
    three_hours
    ship = submit_ship(@project)
    sign_in_as @user
    get edit_project_path(@project)
    card = edit_card
    assert_select card, "details.edit-fold > summary .edit-summary__text", "Ships (1)"
    assert_select card, ".project__ships-list li", 1
    assert_select card, ".project__ships-more", 0

    Ships::Withdraw.call(ship: ship)
    get edit_project_path(@project)
    assert_select ".project__ships-latest .badge", "Withdrawn"
    assert_select ".project__ships-latest a[href=?]", ship_path(ship)
  end

  test "the projects page runs the same number of queries however many ships and projects there are" do
    three_hours
    submit_ship(@project)
    sign_in_as @user
    get projects_path # warm up (session, caches)
    one = count_queries { get projects_path }
    assert_response :success

    ships_on_two_more_projects
    more = count_queries { get projects_path }
    assert_response :success
    assert_select "li.ov-row, section.ov-active", 3
    # Three window queries a project, and one read of its rows for each window of a project that has a ship given back (withdrawn): it never grows with the ships.
    assert_equal one + 9, more, "each extra project costs a fixed number of queries, and its ships cost none"
  end

  # A second and third project with several finished ships each, on top of the first one's waiting ship.
  def ships_on_two_more_projects
    [ "Second Farm", "Third Farm" ].each do |name|
      project = make_project(@user, name: name, hackatime: name.parameterize)
      (7..9).each { |day| code(@user, D[day], HOUR, hackatime: name.parameterize) }
      3.times do
        ship = submit_ship(project)
        Ships::RequestChanges.call(ship: ship, reviewer: @other_user, todos: [ "The demo link does not open" ])
      end
      ship = submit_ship(project)
      travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 2 * HOUR, reduction_reason: "Fewer hours", now: Time.current) }
    end
  end

  test "an unverified user sees the unlock note beside approved coins, a verified one does not" do
    three_hours
    ship = submit_ship(@project)
    travel_to(HOURS_NOW) { Ships::Approve.call(ship: ship, reviewer: @other_user, approved_seconds: 3 * HOUR, reduction_reason: "Fewer hours", now: Time.current) }
    assert_operator Coins::Balance.total(@user), :>, 0, "the coins are credited even though the user is not verified"
    sign_in_as @user

    get ship_path(ship)
    assert_select ".verify-line", text: /Coins locked until you verify your identity/
    assert_select ".verify-line a[href='https://auth.hackclub.com']"
    assert_select ".verify-line form[action='/auth/hack_club'][method=post] input[name=return_to][value='#{ship_path(ship)}']", 1

    @user.update_columns(verification_status: "pending")
    get ship_path(ship)
    assert_select ".verify-line", text: /Locked while Hack Club checks your identity/
    @user.update_columns(verification_status: "verified")
    get ship_path(ship)
    assert_select ".ship-note", 0
    assert_select ".verify-line", 0
  end

  test "a project with a waiting ship cannot be deleted from the projects page" do
    three_hours
    submit_ship(@project)
    sign_in_as @user
    delete project_path(@project)
    assert_redirected_to projects_path
    assert Project.exists?(@project.id)
    follow_redirect!
    assert_select ".toast[data-category='error']", text: /has a ship waiting or approved, so it can't be deleted\./
  end

  test "pages carry no inline styles or scripts" do
    three_hours
    ship = submit_ship(@project)
    sign_in_as @user
    [ projects_path, ship_path(ship) ].each do |path|
      get path
      assert_no_match(/\sstyle="/, response.body)
      assert_select "script:not([src]):not([nonce])", 0
    end
  end

  test "the submitted date is the teen's local date, not the UTC date" do
    three_hours
    @user.update_columns(time_zone: "Pacific Time (US & Canada)")
    ship = submit_ship(@project)
    # 04:40 UTC on Nov 10 is still the evening of Nov 9 in Pacific time.
    ship.update_columns(submitted_at: Time.utc(2026, 11, 10, 4, 40))
    sign_in_as @user

    get ship_path(ship)
    assert_select "dt", "Submitted"
    assert_select "dd", "Nov 9, 2026"
    get edit_project_path(@project)
    assert_select ".project__ships-list a", text: /Nov 9\b/
  end

  test "ship text is not written to the request log" do
    three_hours
    sign_in_as @user
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      post project_ships_path(@project), params: ship_params(description: "UNIQUE-SHIP-TEXT-456")
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "Parameters:"
    assert_not_includes io.string, "UNIQUE-SHIP-TEXT-456"
    assert_not_includes io.string, REPO
  end
end
