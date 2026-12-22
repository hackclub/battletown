require "test_helper"
require "rake"
require_relative "../support/ships_test_support"
require_relative "../support/quests_helper"

# What a player takes into their next ship, and what the pages say around it: the quests and the words of a ship that needed changes or was withdrawn,
# the waiting wording (a typical wait, never "soon"), the dashboard after a rejection, and the rake task that frees sent-back ships.
class ShipCarryOverTest < ActionDispatch::IntegrationTest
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
    @reviewer = users(:new_user)
    @project = make_project(@user)
    (13..15).each { |day| code(@user, D[day], 3600) }
    make_boss(hp: 5000)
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

  def form_params(quest_ids: nil, notes: {}, action: "submit", from: nil)
    params = { ship: { description: "Built the cow physics." }, project: { repo_url: REPO, based_on_tutorial: "false" }, ship_action: action,
               confirm: { shots: "1", readme: "1", playable: "1" } }
    params[:quest_ids] = [ "" ] + quest_ids.map(&:to_s) if quest_ids
    params[:quest_notes] = notes if quest_ids
    params[:from] = from if from
    params
  end

  def send_with_quest(quest)
    post project_ships_path(@project), params: form_params(quest_ids: [ quest.id ], notes: { quest.id.to_s => "Added a duck" }, action: "submit").merge(notes_done: [])
    Ship.order(:id).last
  end

  test "quests of a ship that needed changes come along into the fixed ship, past their window, with what the player wrote" do
    quest = make_quest(starts_on: TODAY, title: "Add a duck")
    sign_in_as @user
    ship = send_with_quest(quest)
    assert_equal [ quest.id ], ship.ship_quests.pluck(:quest_id)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Add a README" ])

    travel_to NOW + 5.days
    get new_project_ship_path(@project, from: ship.id)
    assert_select "input[name='quest_ids[]'][value='#{quest.id}'][checked]"
    assert_select "textarea[name='quest_notes[#{quest.id}]']", text: /Added a duck/

    post project_ships_path(@project), params: form_params(quest_ids: [ quest.id ], notes: { quest.id.to_s => "Added a duck" }, from: ship.id).merge(notes_done: %w[0])
    fixed = Ship.order(:id).last
    assert_not_equal ship.id, fixed.id
    assert_equal [ quest.id ], fixed.ship_quests.pluck(:quest_id), "the quest is attached even though its day is long gone"
  end

  test "a player can remove a carried quest, and it is not attached" do
    quest = make_quest(starts_on: TODAY, title: "Add a duck")
    sign_in_as @user
    ship = send_with_quest(quest)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Add a README" ])
    travel_to NOW + 5.days

    post project_ships_path(@project), params: form_params(quest_ids: [], from: ship.id).merge(notes_done: %w[0])
    assert_empty Ship.order(:id).last.ship_quests
  end

  test "withdrawing a waiting ship carries its words, screenshots rule and quests into the next one" do
    quest = make_quest(starts_on: TODAY, title: "Add a duck")
    sign_in_as @user
    ship = send_with_quest(quest)
    patch withdraw_ship_path(ship)
    assert_equal "withdrawn", ship.reload.status

    travel_to NOW + 5.days
    get new_project_ship_path(@project)
    assert_select "textarea[name='ship[description]']", text: /Built the cow physics/
    assert_select "input[name='from'][value='#{ship.id}']"
    assert_select "input[name='quest_ids[]'][value='#{quest.id}'][checked]"
    assert_select "a[href='/docs/shipping#needs'][target=_blank][rel=noopener]", "What a ship needs" # the form's one quiet link to the docs, in a new tab
  end

  # A ship with a quest, sent back, and the clock past the quest window: the player now comes to the form by the plain "Ship" button.
  def sent_back_with_quest(title: "Add a duck")
    quest = make_quest(starts_on: TODAY, title: title)
    sign_in_as @user
    ship = send_with_quest(quest)
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Add a README" ])
    travel_to NOW + 5.days
    (19..20).each { |day| code(@user, D[day], 3600) }
    [ ship, quest ]
  end

  def ticked(quest) = "input[name='quest_ids[]'][value='#{quest.id}'][checked]"
  def offered(quest) = "input[type=hidden][name='carried_quest_ids[]'][value='#{quest.id}']"

  # What the form posts by itself: no `from`, the carried quests it showed, and the ones still ticked.
  def autosaved(quest, ticked:)
    form_params(quest_ids: ticked ? [ quest.id ] : [], notes: { quest.id.to_s => "Added a duck" }, action: "draft").merge(carried_quest_ids: [ quest.id.to_s ])
  end

  test "the plain ship form brings a sent-back ship's quests and what was written, and they attach" do
    _, quest = sent_back_with_quest

    get new_project_ship_path(@project)
    assert_select ticked(quest)
    assert_select offered(quest)
    assert_select "textarea[name='quest_notes[#{quest.id}]']", text: /Added a duck/

    post project_ships_path(@project), params: autosaved(quest, ticked: true).merge(ship_action: "submit", notes_done: %w[0])
    fixed = Ship.order(:id).last
    assert_predicate fixed, :status_submitted?
    assert_equal [ quest.id ], fixed.ship_quests.pluck(:quest_id)
  end

  test "a draft started before the ship was sent back gets its quests too" do
    quest = make_quest(starts_on: TODAY, title: "Add a duck")
    sign_in_as @user
    first = send_with_quest(quest)
    (16..18).each { |day| code(@user, D[day], 3600) }
    post project_ships_path(@project), params: form_params(action: "draft")
    draft = Ship.order(:id).last
    Ships::RequestChanges.call(ship: first, reviewer: @reviewer, todos: [ "Add a README" ])
    travel_to NOW + 5.days

    get edit_ship_path(draft)
    assert_select ticked(quest)
    assert_select offered(quest)

    patch ship_path(draft), params: autosaved(quest, ticked: true)
    assert_equal [ quest.id ], draft.ship_quests.pluck(:quest_id)
  end

  test "a removed carried quest stays removed on the draft, the next visit and the reship" do
    _, quest = sent_back_with_quest
    ActiveQuest.create!(user: @user, quest: quest)

    post project_ships_path(@project), params: autosaved(quest, ticked: false)
    draft = Ship.order(:id).last
    assert_empty draft.ship_quests
    assert_not ActiveQuest.exists?(user: @user, quest: quest)

    get edit_ship_path(draft)
    assert_select "input[name='quest_ids[]'][value='#{quest.id}']", count: 0
    assert_select offered(quest), count: 0

    patch withdraw_ship_path(draft)
    get new_project_ship_path(@project)
    assert_select "input[name='quest_ids[]'][value='#{quest.id}']", count: 0
    get new_project_ship_path(@project, from: Ship.where(status: "changes_needed").last.id)
    assert_select "input[name='quest_ids[]'][value='#{quest.id}']", count: 0

    post project_ships_path(@project), params: form_params(quest_ids: [ quest.id ], notes: { quest.id.to_s => "x" }).merge(notes_done: %w[0])
    assert_empty Ship.order(:id).last.ship_quests, "a removed quest past its window can't be put back"
  end

  test "a quest removed by mistake can be added back before leaving the form" do
    _, quest = sent_back_with_quest

    post project_ships_path(@project), params: autosaved(quest, ticked: false)
    draft = Ship.order(:id).last
    patch ship_path(draft), params: autosaved(quest, ticked: true)

    assert_equal [ quest.id ], draft.ship_quests.pluck(:quest_id)
    patch withdraw_ship_path(draft)
    get new_project_ship_path(@project)
    assert_select ticked(quest)
  end

  test "a post that never showed the carried quest does not remove it" do
    _, quest = sent_back_with_quest

    post project_ships_path(@project), params: form_params(quest_ids: [], action: "draft")

    get edit_ship_path(Ship.order(:id).last)
    assert_select ticked(quest)
  end

  test "once a later ship is sent, the sent-back ship's quests are not carried again" do
    _, quest = sent_back_with_quest
    post project_ships_path(@project), params: autosaved(quest, ticked: true).merge(ship_action: "submit", notes_done: %w[0])
    (21..22).each { |day| code(@user, D[day], 3600) }

    get new_project_ship_path(@project)
    assert_select ticked(quest), count: 0
  end

  test "a withdrawn draft carries nothing" do
    sign_in_as @user
    post project_ships_path(@project), params: form_params(action: "draft")
    draft = Ship.order(:id).last
    patch withdraw_ship_path(draft)

    get new_project_ship_path(@project)
    assert_select "textarea[name='ship[description]']", text: /Built the cow physics/, count: 0
  end

  test "waiting copy never gives a review time or says soon, and does not promise the next ship opens later" do
    sign_in_as @user
    ship = send_with_quest(make_quest(starts_on: TODAY))
    get ship_path(ship)
    assert_select ".projects-lead", text: /Waiting for review/
    assert_no_match(/\bsoon\b/, response.body.scan(/Waiting for review[^<]*/).join)
    assert_select ".projects-lead", text: /ship again any time/
    assert_no_match(/usually about|\(usually/, response.body)
    assert_select ".projects-lead", text: /\AWaiting for review\. /
  end

  test "after a rejection the dashboard's next step is to start the next project, and the rejected ship stays reachable" do
    sign_in_as @user
    ship = send_with_quest(make_quest(starts_on: TODAY))
    Ships::Reject.call(ship: ship, reviewer: @reviewer, reason: "Not your own work")

    get dashboard_path
    assert_select ".stage a.stage__cta[href=?]", link_projects_path, text: /Start your next project/
    assert_select ".stage a[href=?]", ship_path(ship), text: /See the rejected ship/

    get projects_path
    assert_select ".ov-row", text: /Rejected/
    get edit_project_path(@project)
    assert_select ".project__ships-latest a[href=?]", ship_path(ship)
    assert_select ".project__ships-closed", text: /can't be shipped again/
  end

  test "the dashboard offers the next ship while one waits, and the project page lists both open ships" do
    sign_in_as @user
    first = send_with_quest(make_quest(starts_on: TODAY))
    get dashboard_path
    assert_select ".stage a.stage__cta[href=?]", ship_path(first), count: 0 # nothing new to ship yet: keep coding, never the waiting ship

    (16..18).each { |day| code(@user, D[day], 7200) } # past 4.5 hours: the dashboard prompts the next ship (rule 2) while the first waits
    get dashboard_path
    assert_select ".stage .stage__cta", text: /ship Space Farm/i

    post project_ships_path(@project), params: form_params.merge(notes_done: [])
    second = Ship.order(:id).last
    assert_predicate second, :status_submitted?
    assert_empty first.window_dates & second.window_dates
    get dashboard_path
    assert_select ".stage a.stage__cta[href=?]", ship_path(second), count: 0

    get edit_project_path(@project)
    assert_select "a[href=?]", ship_path(first)
    assert_select "a[href=?]", ship_path(second)
  end

  test "a ship withdrawn by a rejection says so on its own page" do
    sign_in_as @user
    first = send_with_quest(make_quest(starts_on: TODAY))
    (16..18).each { |day| code(@user, D[day], 3600) }
    post project_ships_path(@project), params: form_params.merge(notes_done: [])
    second = Ship.order(:id).last
    Ships::Reject.call(ship: first, reviewer: @reviewer, reason: "Not your own work")

    get ship_path(second)
    assert_select ".projects-lead", text: /withdrawn because this project was rejected/
    get ship_path(first)
    assert_select ".projects-hint", text: /other open ship on this project was withdrawn too/
  end

  test "a draft beside a waiting ship that is then sent back still asks for the reviewer's to-dos" do
    sign_in_as @user
    first = send_with_quest(make_quest(starts_on: TODAY))
    (16..18).each { |day| code(@user, D[day], 3600) }
    post project_ships_path(@project), params: form_params(action: "draft")
    draft = Ship.order(:id).last
    assert_predicate draft, :status_draft?
    Ships::RequestChanges.call(ship: first, reviewer: @reviewer, todos: [ "Add a README", "Fix the demo link" ])

    get new_project_ship_path(@project, from: first.id)
    assert_redirected_to edit_ship_path(draft)
    follow_redirect!
    assert_select "input[type=checkbox][name='notes_done[]']", 2
    assert_select ".ship-notes, .reviewer-notes", text: /Add a README/
  end

  test "the rake task frees changes-needed ships marked spent, dry run by default, and keeps their kill credit" do
    sign_in_as @user
    ship = send_with_quest(make_quest(starts_on: TODAY))
    Ships::RequestChanges.call(ship: ship, reviewer: @reviewer, todos: [ "Add a README" ])
    ship.update_columns(hours_spent: true)
    Rails.application.load_tasks unless Rake::Task.task_defined?("ships:free_boss_spent_changes_needed")
    task = Rake::Task["ships:free_boss_spent_changes_needed"]

    assert_output(/would_free=1/) { task.execute }
    assert ship.reload.hours_spent

    ENV["APPLY"] = "1"
    assert_output(/freed=1/) { task.execute }
    ship.reload
    assert_not ship.hours_spent
    assert ship.boss_counted
  ensure
    ENV.delete("APPLY")
  end
end
