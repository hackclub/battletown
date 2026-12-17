require "test_helper"
require_relative "../support/ships_test_support"
require_relative "../support/quests_helper"

# The player side of daily quests: the ship form's picker, attaching at submit (cap, expiry, once per player) and the dashboard card.
class QuestAttachTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include QuestsHelper

  D = ->(day) { Date.new(2026, 11, day) }

  setup do
    OmniAuth.config.test_mode = true
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    Flipper.enable(:quests)
    travel_to NOW
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    @project = make_project(@user)
    (13..15).each { |day| code(@user, D[day], 3600) }
  end

  teardown do
    travel_back
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def ship_form(quest_ids, action: "submit", notes: :fill)
    params = { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: action }
    params[:quest_ids] = [ "" ] + Array(quest_ids).map(&:to_s) unless quest_ids.nil?
    params[:quest_notes] = notes == :fill ? Array(quest_ids).to_h { |id| [ id.to_s, "Did the thing for #{id}" ] } : notes unless quest_ids.nil? || notes.nil?
    post project_ships_path(@project), params: params
  end

  def attached = ShipQuest.where(user_id: @user.id).order(:id).map(&:quest_id)

  test "the ship form offers only today's quests (the window is 0 days), never past or future ones, with a checkbox each" do
    live = make_quest(starts_on: TODAY, title: "Live today")
    recent = make_quest(starts_on: TODAY - 1, title: "Yesterday")
    expired = make_quest(starts_on: TODAY - 4, title: "Four days ago")
    future = make_quest(starts_on: TODAY + 1, title: "Tomorrow")
    sign_in_as @user
    get new_project_ship_path(@project)

    assert_response :success
    assert_select "input[type=checkbox][name='quest_ids[]'][value='#{live.id}']"
    assert_select "[data-quest-option='#{live.id}'] .ship-bonus", text: "+10%"
    assert_select "input[name='quest_ids[]'][value='#{recent.id}']", 0, "yesterday's quest is gone unless the player selected it"
    assert_select "input[name='quest_ids[]'][value='#{expired.id}']", 0
    assert_select "input[name='quest_ids[]'][value='#{future.id}']", 0
    assert_no_match(/Tomorrow/, response.body)
  end

  test "ticked quests are attached to the ship, unconfirmed, one of each difficulty" do
    quests = %w[easy medium hard easy hard].map { |tier| make_quest(difficulty: tier) }
    sign_in_as @user
    ship_form(quests.map(&:id))

    ship = Ship.order(:id).last
    assert_equal "submitted", ship.status
    assert_equal quests.first(3).map(&:id), attached, "the second easy and hard quests are dropped"
    assert_equal [ ship.id ], ShipQuest.pluck(:ship_id).uniq
    assert_equal 0, ShipQuest.confirmed.count
  end

  test "a ticked quest needs a note to submit: the form comes back with the typed text and the error beside that quest, nothing is saved" do
    a = make_quest(title: "Quest A")
    b = make_quest(title: "Quest B")
    other = make_quest(title: "Unticked")
    sign_in_as @user
    ship_form([ a.id, b.id ], notes: { a.id.to_s => "Added a help screen", b.id.to_s => "  " })

    assert_response :unprocessable_content
    assert_equal 0, Ship.count
    assert_equal [], attached
    assert_select "#quest-note-#{b.id}-error", text: "Say what you did for this quest, or remove it with the button below."
    assert_select "[data-quest-id='#{b.id}'] button[data-action='ship-form#dropQuest'][data-id='#{b.id}']", text: "Remove this quest"
    assert_select "#quest-note-#{a.id}-error", 0
    assert_select "textarea[name='quest_notes[#{a.id}]']", text: "Added a help screen"
    assert_select "textarea[name='quest_notes[#{other.id}]']", text: ""
    assert_select "textarea[name='ship[description]']", text: "Built the cow physics."
  end

  test "an unticked quest needs no note, a submit with notes saves each one, and editing the draft shows them" do
    a = make_quest
    other = make_quest
    sign_in_as @user
    ship_form([ a.id ], action: "draft", notes: {})
    draft = Ship.order(:id).last
    assert draft.status_draft?, "a draft may leave the note empty"
    patch ship_path(draft), params: { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "draft",
                                      quest_ids: [ "", a.id.to_s ], quest_notes: { a.id.to_s => "Added a help screen: press ?" } }
    get edit_ship_path(draft)
    assert_select "textarea[name='quest_notes[#{a.id}]']", text: "Added a help screen: press ?"

    patch ship_path(draft), params: { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "submit",
                                      quest_ids: [ "", a.id.to_s ], quest_notes: { a.id.to_s => "Added a help screen: press ?", other.id.to_s => "ignored" } }
    assert_redirected_to ship_path(draft)
    assert_equal [ [ a.id, "Added a help screen: press ?" ] ], ShipQuest.where(user_id: @user.id).pluck(:quest_id, :note)
  end

  test "an expired quest cannot be attached even if a form sends its id" do
    old = make_quest(starts_on: TODAY - 1)
    fresh = make_quest
    sign_in_as @user
    ship_form([ old.id, fresh.id ])

    assert_equal [ fresh.id ], attached
  end

  test "a draft keeps its quests, they can be changed, and a form with no quest field leaves them alone" do
    a = make_quest
    b = make_quest
    sign_in_as @user
    ship_form([ a.id ], action: "draft")
    draft = Ship.order(:id).last
    assert_equal [ a.id ], attached

    patch ship_path(draft), params: { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "draft", quest_ids: [ "", b.id.to_s ] }
    assert_equal [ b.id ], attached

    patch ship_path(draft), params: { ship: { description: "Built the cow physics again." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "draft" }
    assert_equal [ b.id ], attached, "nothing about quests was sent, nothing changes"

    patch ship_path(draft), params: { ship: { description: "Built the cow physics again." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "draft", quest_ids: [ "" ] }
    assert_equal [], attached, "every box unticked clears them"
  end

  test "a quest a reviewer already confirmed for the player does nothing when attached to a later ship" do
    quest = make_quest
    first_project = make_project(@user, name: "Earlier", hackatime: "earlier")
    code(@user, D[14], 3600, hackatime: "earlier")
    earlier = submit_ship(first_project)
    ShipQuest.create!(ship: earlier, quest: quest, user: @user, confirmed_at: Time.current)
    sign_in_as @user
    ship_form([ quest.id ])

    assert_equal [ earlier.id ], ShipQuest.where(quest_id: quest.id).pluck(:ship_id)
  end

  test "nothing is attached or shown while the flag is off" do
    quest = make_quest
    Flipper.disable(:quests)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "input[name='quest_ids[]']", 0
    ship_form([ quest.id ])
    assert_equal [], attached
  end

  test "an approved ship's page adds the quest bonus to the sum and names the confirmed quest with its percent" do
    quest = make_quest(title: "Hard one", difficulty: "hard")
    ship = submit_ship(@project)
    ShipQuest.create!(ship: ship, quest: quest, user: @user)
    Ships::Approve.call(ship: ship, reviewer: users(:new_user), approved_seconds: Ships::Approve.seconds_from_hours(ship, nil), confirmed_quest_ids: [ quest.id ], now: NOW)
    sign_in_as @user
    get ship_path(ship)

    assert_response :success
    assert_match(/quest bonus coins?/, response.body)
    assert_select ".ship-result strong", text: "Hard one"
    assert_select ".ship-result .badge[data-variant=tier-hard]", text: "Hard · +15%"
  end

  test "an approved ship's page says quietly which attached quests were not counted, and never doubles a full stop" do
    counted = make_quest(title: "Counted one", difficulty: "easy")
    missed = make_quest(title: "Missed one", difficulty: "medium")
    also_missed = make_quest(title: "Also missed", difficulty: "hard") # one of each difficulty: a ship carries no more
    ship = submit_ship(@project)
    [ counted, missed, also_missed ].each { |quest| ShipQuest.create!(ship: ship, quest: quest, user: @user) }
    Ships::Approve.call(ship: ship, reviewer: users(:new_user), approved_seconds: ship.coded_seconds - 1800, reduction_reason: "Idle time.", confirmed_quest_ids: [ counted.id ], now: NOW)
    sign_in_as @user
    get ship_path(ship)

    assert_response :success
    assert_select ".ship-result p.projects-hint.muted", text: "Not counted: Missed one, Also missed"
    assert_select ".ship-result p.projects-hint.muted", text: /approved .*: Idle time\.\z/
    assert_no_match(/Idle time\.\./, response.body)

    ship.update_columns(approved_hours_reason: "Idle time")
    get ship_path(ship)
    assert_select ".ship-result p.projects-hint.muted", text: /: Idle time\.\z/

    Flipper.disable(:quests)
    get ship_path(ship)
    assert_select ".ship-result", text: /Not counted/, count: 0
  end

  test "the dashboard shows today's quests with the player's own state, and nothing for the flag off" do
    attached_quest = make_quest(title: "Attached one", difficulty: "hard")
    confirmed_quest = make_quest(title: "Confirmed one")
    open_quest = make_quest(title: "Open one")
    make_quest(starts_on: TODAY - 1, title: "Yesterday only")
    ship = submit_ship(@project)
    ShipQuest.create!(ship: ship, quest: attached_quest, user: @user)
    ShipQuest.create!(ship: ship, quest: confirmed_quest, user: @user, confirmed_at: Time.current)
    sign_in_as @user
    get dashboard_path

    assert_response :success
    assert_select ".stage__quest-rows .quest-row", 3
    assert_select "dialog.modal--quests .quest-row", 3, "the same rows are in the pop-up sheet for narrow windows"
    assert_select ".stage__quest-rows .quest-row--attached .quest-row__percent", text: "Adds +15%"
    assert_select ".stage__quest-rows .quest-row--attached .quest-row__tier", text: "Hard"
    assert_select ".stage__quest-rows .quest-row--open .quest-row__percent", text: "Adds +10%"
    assert_select ".stage__quest-rows .quest-row--attached .quest-row__btn", text: /On your ship/
    assert_select ".stage__quest-rows .quest-row--confirmed .quest-row__btn", text: /Confirmed/
    assert_select ".stage__quest-rows .quest-row--open button", text: "Set active"
    assert_select ".quest-today", 0, "the big card under the stage is gone"
    assert_match open_quest.title, response.body
    assert_no_match(/Yesterday only/, response.body)

    Flipper.disable(:quests)
    get dashboard_path
    assert_select ".stage__quests", 0
  end

  def set_active(quest, delete: false, row: true)
    headers = row ? { "X-Quest-Row" => "1" } : {}
    delete ? delete(quest_active_path(quest), headers: headers) : post(quest_active_path(quest), headers: headers)
  end

  test "Set active marks a quest, the row comes back as Active, and tapping again turns it off" do
    quest = make_quest(title: "Add a duck")
    sign_in_as @user
    set_active(quest)
    assert_response :success
    assert_equal [ quest.id ], ActiveQuest.where(user_id: @user.id).pluck(:quest_id)
    assert_select "li.quest-row--active .quest-row__btn--on[aria-pressed=true]", text: /Active/

    get dashboard_path
    assert_select ".stage__quest-rows .quest-row--active", 1
    assert_select ".stage__quests-count", text: "1"

    set_active(quest, delete: true)
    assert_response :success
    assert_equal 0, ActiveQuest.where(user_id: @user.id).count
    assert_select "li.quest-row--open button", text: "Set active"
  end

  test "without JavaScript the form posts and the dashboard redraws" do
    quest = make_quest
    sign_in_as @user
    set_active(quest, row: false)
    assert_redirected_to dashboard_path
    assert_equal 1, ActiveQuest.where(user_id: @user.id).count
  end

  test "one easy, one medium and one hard quest can be active at once, three in all" do
    quests = %w[easy medium hard].map { |difficulty| make_quest(difficulty: difficulty) }
    sign_in_as @user
    quests.each { |quest| set_active(quest) }

    assert_response :success
    assert_equal quests.map(&:id).sort, ActiveQuest.where(user_id: @user.id).pluck(:quest_id).sort
  end

  test "the cap of max_per_ship still refuses a quest of a new difficulty when that many are active" do
    quests = %w[easy medium hard].map { |difficulty| make_quest(difficulty: difficulty) }
    quests.each { |quest| ActiveQuest.create!(user_id: @user.id, quest_id: quest.id, created_at: Time.current) }
    extra = Quest.new(starts_on: TODAY, title: "Odd one", description: "x", difficulty: "legendary").tap { |quest| quest.save!(validate: false) }
    board = Quests::Board.for(@user, now: NOW)
    assert_match(/3 active quests at once/, board.activate(extra))
    assert_equal 3, ActiveQuest.where(user_id: @user.id).count
  end

  test "selecting a second quest of the same difficulty replaces the first: today's one comes back open, with no confirm" do
    first = make_quest(title: "First medium")
    second = make_quest(title: "Second medium")
    sign_in_as @user
    set_active(first)
    get dashboard_path
    assert_select ".stage__quest-rows li[data-quest-row='#{second.id}'] form[data-turbo-confirm]", 0, "a today quest can be picked again, so no warning"

    set_active(second)
    assert_response :success
    assert_equal [ second.id ], ActiveQuest.where(user_id: @user.id).pluck(:quest_id)
    assert_select "li[data-quest-row='#{second.id}'].quest-row--active"
    assert_select "li[data-quest-row='#{first.id}'].quest-row--open button", text: "Set active"
  end

  test "a player who already holds two of one difficulty (rows from before the rule) swaps without an error: both are dropped" do
    old_a = make_quest(title: "Old a")
    old_b = make_quest(title: "Old b")
    [ old_a, old_b ].each { |quest| ActiveQuest.new(user_id: @user.id, quest_id: quest.id, created_at: Time.current).save!(validate: false) }
    fresh = make_quest(title: "Fresh medium")
    sign_in_as @user
    get dashboard_path
    assert_response :success
    set_active(fresh)
    assert_response :success
    assert_equal [ fresh.id ], ActiveQuest.where(user_id: @user.id).pluck(:quest_id)
  end

  test "replacing a held quest warns first, names the quest and its difficulty, and the held row is gone after the swap" do
    held = hold(make_quest(starts_on: TODAY - 5, title: "Add a dark mode"))
    today_medium = make_quest(title: "Today medium")
    today_easy = make_quest(title: "Today easy", difficulty: "easy")
    sign_in_as @user
    get dashboard_path

    form = css_select(".stage__quest-rows li[data-quest-row='#{today_medium.id}'] form[data-turbo-confirm]").first
    assert_equal "You already have a medium quest. Selecting this one drops \"Add a dark mode\", and its window has closed, so you can't pick it again.", form["data-turbo-confirm"]
    assert_select ".stage__quest-rows li[data-quest-row='#{today_easy.id}'] form[data-turbo-confirm]", 0, "no held easy quest to drop"

    set_active(today_medium)
    assert_response :success
    assert_equal [ today_medium.id ], ActiveQuest.where(user_id: @user.id).pluck(:quest_id)
    assert_select "li[data-quest-gone][data-quest-row='#{held.quest_id}']"
    get dashboard_path
    assert_select ".stage__quest-rows li[data-quest-row='#{held.quest_id}']", 0
  end

  test "the model refuses a second active quest of one difficulty even when the service is bypassed" do
    a = make_quest
    b = make_quest
    ActiveQuest.create!(user_id: @user.id, quest_id: a.id, created_at: Time.current)
    assert_not ActiveQuest.new(user_id: @user.id, quest_id: b.id, created_at: Time.current).valid?
    assert ActiveQuest.new(user_id: @user.id, quest_id: make_quest(difficulty: "hard").id, created_at: Time.current).valid?
  end

  test "an expired quest, a future one, or one a reviewer already counted cannot be set active" do
    old = make_quest(starts_on: TODAY - 4)
    future = make_quest(starts_on: TODAY + 1)
    counted = make_quest
    ShipQuest.create!(ship: submit_ship(@project), quest: counted, user: @user, confirmed_at: Time.current)
    sign_in_as @user
    [ old, future, counted ].each do |quest|
      set_active(quest)
      assert_response :unprocessable_content
    end
    assert_equal 0, ActiveQuest.count
  end

  test "active quests are ticked on the next ship form, still editable, and used up when the ship is saved" do
    a = make_quest(title: "Active one", difficulty: "easy")
    b = make_quest(title: "Active two", difficulty: "hard")
    other = make_quest(title: "Not active")
    sign_in_as @user
    set_active(a)
    set_active(b)
    get new_project_ship_path(@project)
    assert_select "input[name='quest_ids[]'][value='#{a.id}'][checked]"
    assert_select "input[name='quest_ids[]'][value='#{b.id}'][checked]"
    assert_select "input[name='quest_ids[]'][value='#{other.id}'][checked]", 0

    ship_form([ a.id, other.id ]) # one untick, one tick of their own
    assert_equal [ a.id, other.id ], attached
    assert_equal [ b.id ], ActiveQuest.where(user_id: @user.id).pluck(:quest_id), "only the quests the ship carries are used up"
  end

  test "nobody can set another player's quest state, signed-out visitors are sent to sign in, and the flag off is a 404" do
    quest = make_quest
    post quest_active_path(quest)
    assert_response :redirect
    sign_in_as @user
    Flipper.disable(:quests)
    post quest_active_path(quest)
    assert_response :not_found
    assert_equal 0, ActiveQuest.count
  end

  # A quest selected inside its window and still selected after it closed (set active through the table: the controller refuses an expired one).
  def hold(quest) = ActiveQuest.create!(user_id: @user.id, quest_id: quest.id, created_at: Time.current)

  test "a selected quest past its window is held: it stays on the dashboard, says so, and counts against the active cap" do
    held = hold(make_quest(starts_on: TODAY - 5, title: "Five days old"))
    unselected = make_quest(starts_on: TODAY - 5, title: "Dropped old one")
    make_quest(title: "Today one")
    sign_in_as @user
    get dashboard_path

    assert_select ".stage__quest-rows li[data-quest-row='#{held.quest_id}'].quest-row--active .quest-row__held", text: /Held for you · from Wed 11 Nov/
    assert_select ".stage__quest-rows li[data-quest-row='#{unselected.id}']", 0
    assert_select ".stage__quests-count", text: "1"
    assert_equal [ held.quest_id ], Quests::Board.for(@user, now: NOW).active_ids

    set_active(make_quest(difficulty: "easy"))
    set_active(make_quest(difficulty: "hard"))
    assert_equal 3, Quests::Board.for(@user, now: NOW).active_ids.size, "the held quest keeps its slot next to an easy and a hard one"
  end

  test "unselecting a held quest (any selected quest from a past day) asks first, one from today does not" do
    held = hold(make_quest(starts_on: TODAY - 1))
    fresh = make_quest(title: "Fresh", difficulty: "easy")
    sign_in_as @user
    set_active(fresh)
    get dashboard_path

    assert_select ".stage__quest-rows li[data-quest-row='#{held.quest_id}'] form[data-turbo-confirm*='window has closed']"
    assert_select ".stage__quest-rows li[data-quest-row='#{fresh.id}'] form[data-turbo-confirm]", 0
    assert_select ".stage__quest-rows li[data-quest-row='#{fresh.id}'] form"
  end

  test "a held quest is on the ship form pre-ticked, can be attached, and a submitted ship uses it up" do
    held = hold(make_quest(starts_on: TODAY - 5, title: "Held one"))
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "input[name='quest_ids[]'][value='#{held.quest_id}'][checked]"
    assert_select "#ship-item-quest-#{held.quest_id} .ship-item__hint", text: /Held for you/

    ship_form([ held.quest_id ])
    assert_equal [ held.quest_id ], attached
    assert_equal 0, ActiveQuest.where(user_id: @user.id).count, "a submitted ship completes the hold"
  end

  test "a draft keeps the hold, so unticking it there does not lose the quest" do
    held = hold(make_quest(starts_on: TODAY - 5))
    sign_in_as @user
    ship_form([ held.quest_id ], action: "draft")
    assert_equal [ held.quest_id ], attached
    assert_equal 1, ActiveQuest.where(user_id: @user.id).count
    ship = Ship.where(user_id: @user.id).last
    patch ship_path(ship), params: { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: "draft", quest_ids: [ "" ] }
    assert_equal [], attached
    assert_equal 1, ActiveQuest.where(user_id: @user.id).count
  end

  test "an expired quest that was never selected is refused as before, and a turned-off held quest is lost" do
    never = make_quest(starts_on: TODAY - 5)
    held = hold(make_quest(starts_on: TODAY - 6))
    sign_in_as @user
    delete quest_active_path(held.quest_id), headers: { "X-Quest-Row" => "1" }
    ship_form([ never.id, held.quest_id ])
    assert_equal [], attached
    get new_project_ship_path(@project)
    assert_select "input[name='quest_ids[]'][value='#{held.quest_id}']", 0
  end
end
