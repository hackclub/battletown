require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ships_test_support"
require_relative "../support/quests_helper"
require_relative "../support/ship_images_helper"

# The staff side of daily quests: the hand-written schedule (one at a time and a week at once, edit and delete until a quest goes live),
# the picture, and the reviewer's checkboxes on the ship page.
class AdminQuestsTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport
  include QuestsHelper
  include ShipImagesHelper

  setup do
    Flipper.enable(:quests)
    travel_to NOW
    @admin = users(:onboarded)
  end

  teardown { travel_back }

  def new_quest(day, title: "Add a duck", description: "Add a feature involving ducks.")
    post "/admin/quests", params: { quest: { starts_on: day.iso8601, title: title, description: description } }
  end

  test "staff can author quests while the flag is off, and a non-admin or a signed-out visitor still gets a 404" do
    Flipper.disable(:quests)
    as_admin(@admin)
    [ "/admin/quests", "/admin/quests/new", "/admin/quests/bulk" ].each do |path|
      get path
      assert_response :success, path
    end
    assert_difference -> { Quest.daily.count }, 1 do
      new_quest(TODAY + 2)
    end
    assert_redirected_to "/admin/quests"
    get "/admin/"
    assert_select "a[href=?]", "/admin/quests"

    reset!
    get "/admin/quests"
    assert_response :not_found
    sign_in_as users(:new_user)
    [ "/admin/quests", "/admin/quests/new", "/admin/quests/bulk" ].each do |path|
      get path
      assert_response :not_found, path
    end
    assert_no_difference -> { Quest.daily.count } do
      new_quest(TODAY + 3)
      post "/admin/quests/bulk", params: { bulk: { starts_on: (TODAY + 4).iso8601, rows: { "0" => { "0" => { "title" => "T", "description" => "D" } } } } }
    end
    assert_response :not_found
  end

  test "a quest staff wrote ahead stays off the player dashboard while the flag is off" do
    Flipper.disable(:quests)
    make_quest(starts_on: TODAY, title: "Hidden duck quest", difficulty: "easy")
    sign_in_as users(:onboarded)
    get "/dashboard"
    assert_response :success
    assert_no_match(/Hidden duck quest/, response.body)
  end

  test "the schedule marks empty days as needing quests and a covered day as covered" do
    as_admin(@admin)
    %w[easy medium hard].each { |tier| make_quest(starts_on: TODAY + 1, title: "Quest #{tier}", difficulty: tier) }
    make_quest(starts_on: TODAY + 3, title: "Only medium", difficulty: "medium")
    get "/admin/quests"

    assert_response :success
    assert_select "#quest-day-#{(TODAY + 1).iso8601}" do |heads|
      assert_match(/Covered/, heads.first.parent.text)
    end
    assert_select "#quest-day-#{(TODAY + 2).iso8601}" do |heads|
      assert_match(/No quests yet/, heads.first.parent.text)
    end
    assert_select "#quest-day-#{(TODAY + 3).iso8601}" do |heads|
      assert_match(/Needs an easy and a hard quest/, heads.first.parent.text, "a day missing tiers says which")
    end
    assert_select "a[href=?]", "/admin/quests/new?day=#{(TODAY + 3).iso8601}&difficulty=hard"
    assert_match "Hard · +15%", response.body
    assert_match(/days? still need quests/, response.body)
  end

  test "staff hand-write one quest for a day, and it shows on the schedule" do
    as_admin(@admin)
    assert_difference -> { Quest.daily.count }, 1 do
      new_quest(TODAY + 2, title: "Add a duck", description: "Make it quack.")
    end
    quest = Quest.daily.last
    assert_redirected_to "/admin/quests"
    assert_equal [ TODAY + 2, TODAY + 2, "Add a duck" ], [ quest.starts_on, quest.ends_on, quest.title ]
    assert_equal "quest_created", AdminAuditEvent.order(:id).last.action

    get "/admin/quests"
    assert_match "Add a duck", response.body
    assert_match "Make it quack.", response.body
  end

  test "staff choose the difficulty of a quest; an unknown one is refused" do
    as_admin(@admin)
    post "/admin/quests", params: { quest: { starts_on: (TODAY + 2).iso8601, title: "Hard one", description: "Do it.", difficulty: "hard" } }
    assert_equal "hard", Quest.daily.last.difficulty
    assert_equal "hard", AdminAuditEvent.order(:id).last.metadata["difficulty"]
    assert_no_difference -> { Quest.count } do
      post "/admin/quests", params: { quest: { starts_on: (TODAY + 2).iso8601, title: "Odd", description: "Do it.", difficulty: "impossible" } }
    end
    assert_response :unprocessable_content
    get "/admin/quests/new"
    assert_select "select[name='quest[difficulty]'] option", 3
    assert_select "select[name='quest[difficulty]'] option[selected]", text: /Medium/
  end

  test "a quest needs a title and a description, and cannot be scheduled on a day that is over" do
    as_admin(@admin)
    assert_no_difference -> { Quest.count } do
      new_quest(TODAY + 2, title: "", description: "")
      assert_response :unprocessable_content
      new_quest(TODAY - 2)
      assert_response :unprocessable_content
      assert_match "already over", response.body
    end
  end

  test "a quest title and description must fit the dashboard row, and the form shows the limits with a live count" do
    config = Quests::Config.current
    as_admin(@admin)
    assert_no_difference -> { Quest.count } do
      new_quest(TODAY + 2, title: "t" * (config.title_max_chars + 1))
      assert_response :unprocessable_content
      assert_match "can be at most #{config.title_max_chars} characters", response.body
      new_quest(TODAY + 2, description: "d" * (config.description_max_chars + 1))
      assert_response :unprocessable_content
      assert_match "can be at most #{config.description_max_chars} characters", response.body
    end
    new_quest(TODAY + 2, title: "t" * config.title_max_chars, description: "d" * config.description_max_chars)
    assert_equal 1, Quest.daily.where(starts_on: TODAY + 2).count

    get "/admin/quests/new"
    assert_select "[data-controller='char-count'][data-char-count-max-value='#{config.title_max_chars}'] input[maxlength='#{config.title_max_chars}']"
    assert_select "[data-controller='char-count'][data-char-count-max-value='#{config.description_max_chars}'] textarea[maxlength='#{config.description_max_chars}']"
    get "/admin/quests/bulk"
    assert_select "[data-controller='char-count'] input[maxlength='#{config.title_max_chars}']"
  end

  test "the optional picture is re-encoded and served to signed-in players once the quest is live" do
    as_admin(@admin)
    post "/admin/quests", params: { quest: { starts_on: TODAY.iso8601, title: "Duck", description: "Quack.", image: upload_file(png_bytes(40, 30)) } }
    quest = Quest.daily.last
    assert quest.image?
    assert_equal "RIFF", quest.image_content.byteslice(0, 4)
    get quest.image_path
    assert_response :success
    assert_equal "image/webp", response.media_type
    reset!
    get quest.image_path
    assert_response :redirect, "signed-out visitors are sent to sign in"
  end

  test "a week at once: seven days of up to three rows, empty rows skipped, all saved together" do
    as_admin(@admin)
    rows = { "0" => { "0" => { "title" => "Mon one", "description" => "A" }, "1" => { "title" => "Mon two", "description" => "B" }, "2" => { "title" => "", "description" => "" } },
             "3" => { "0" => { "title" => "Thu one", "description" => "C" } } }
    assert_difference -> { Quest.daily.count }, 3 do
      post "/admin/quests/bulk", params: { bulk: { starts_on: (TODAY + 1).iso8601, rows: rows } }
    end
    assert_redirected_to "/admin/quests"
    assert_equal({ TODAY + 1 => 2, TODAY + 4 => 1 }, Quest.daily.group(:starts_on).count)
    assert_equal [ "easy", "medium", "easy" ], Quest.daily.order(:starts_on, :id).pluck(:difficulty), "the three rows of a day are its easy, medium and hard quest"
    assert_equal "quests_bulk_created", AdminAuditEvent.order(:id).last.action
  end

  test "a week with one bad row saves nothing and keeps what was typed" do
    as_admin(@admin)
    rows = { "0" => { "0" => { "title" => "Fine", "description" => "OK" } }, "1" => { "0" => { "title" => "No description", "description" => "" } } }
    assert_no_difference -> { Quest.count } do
      post "/admin/quests/bulk", params: { bulk: { starts_on: (TODAY + 1).iso8601, rows: rows } }
    end
    assert_response :unprocessable_content
    assert_match "No description", response.body
    assert_match "Fine", response.body
  end

  test "a quest that has not gone live can be edited, moved and deleted; one that has cannot" do
    as_admin(@admin)
    future = make_quest(starts_on: TODAY + 3, title: "Later")
    patch "/admin/quests/#{future.id}", params: { quest: { starts_on: (TODAY + 4).iso8601, title: "Later, renamed", description: "New words." } }
    assert_redirected_to "/admin/quests"
    assert_equal [ TODAY + 4, "Later, renamed" ], [ future.reload.starts_on, future.title ]

    assert_difference -> { Quest.count }, -1 do
      delete "/admin/quests/#{future.id}"
    end
    assert_equal "quest_deleted", AdminAuditEvent.order(:id).last.action

    live = make_quest(starts_on: TODAY, title: "Live now")
    get "/admin/quests"
    assert_no_match(/time zone/i, response.body, "the schedule says it in plain words, not with time zones")
    patch "/admin/quests/#{live.id}", params: { quest: { starts_on: TODAY.iso8601, title: "Changed", description: "x" } }
    assert_redirected_to "/admin/quests"
    assert_equal "Live now", live.reload.title
    assert_no_difference -> { Quest.count } do
      delete "/admin/quests/#{live.id}"
    end
    get "/admin/quests/#{live.id}/edit"
    assert_redirected_to "/admin/quests"
  end

  test "the retired weekly quests never show on the schedule or can be reached" do
    legacy = Quest.new(starts_on: TODAY + 1, title: "Weekly quest (retired)", legacy: true).tap { |quest| quest.save!(validate: false) }
    as_admin(@admin)
    get "/admin/quests"
    assert_no_match(/Weekly quest \(retired\)/, response.body)
    get "/admin/quests/#{legacy.id}/edit"
    assert_response :not_found
  end
end

class AdminQuestReviewTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipsTestSupport
  include QuestsHelper

  D = ->(day) { Date.new(2026, 11, day) }
  REVIEW_NOW = Time.utc(2026, 11, 10, 12)

  setup do
    Flipper.enable(:quests)
    travel_to REVIEW_NOW
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    @project = make_project(@teen, name: "Cow Game")
    code(@teen, D[9], 5 * 3600)
    @ship = submit_ship(@project)
    @duck = make_quest(starts_on: D[9], title: "Duck quest")
    @cow = make_quest(starts_on: D[9], title: "Cow quest", difficulty: "hard")
    [ @duck, @cow ].each { |quest| ShipQuest.create!(ship: @ship, quest: quest, user: @teen) }
  end

  teardown { travel_back }

  test "the review page shows each quest's note in the player's words under its title" do
    @ship.ship_quests.find_by(quest: @duck).update!(note: "Put a duck on the title screen")
    as_admin(@admin)
    get "/admin/ships/#{@ship.id}"
    assert_select ".quest-checks__note", text: /Put a duck on the title screen/
    assert_select ".quest-checks__item", text: /The player left no answer/
  end

  test "the review page lists the attached quests with a checkbox each, and only ticked ones pay" do
    as_admin(@admin)
    get "/admin/ships/#{@ship.id}"
    assert_select "input[type=checkbox][name='confirmed_quest_ids[]']", 2
    assert_match "Duck quest", response.body
    assert_match "Cow quest", response.body

    patch "/admin/ships/#{@ship.id}/approve", params: { confirmed_quest_ids: [ @duck.id.to_s ] }
    assert_equal "approved", @ship.reload.status
    assert_equal [ 5 ], CoinTransaction.where(user_id: @teen.id, kind: "quest_reward").pluck(:amount)
    assert ShipQuest.find_by!(ship: @ship, quest: @duck).confirmed?
    assert_not ShipQuest.find_by!(ship: @ship, quest: @cow).confirmed?
    audit = AdminAuditEvent.where(action: "ship_approved").last
    assert_equal [ @duck.id.to_s, 5 ], [ audit.metadata["quest_ids"], audit.metadata["quest_coins"] ]
  end

  test "approving with nothing ticked pays no quest coins, and a rejection pays nothing" do
    as_admin(@admin)
    patch "/admin/ships/#{@ship.id}/approve"
    assert_equal 0, CoinTransaction.where(kind: "quest_reward").count

    other = make_project(@teen, name: "Website", hackatime: "website")
    code(@teen, D[9], 3600, hackatime: "website")
    second = submit_ship(other)
    ShipQuest.create!(ship: second, quest: @cow, user: @teen)
    patch "/admin/ships/#{second.id}/reject", params: { reason_note: "Not enough yet" }
    assert_equal "rejected", second.reload.status
    assert_equal 0, CoinTransaction.where(kind: "quest_reward").count
  end

  test "a quest already counted on an earlier ship is shown as counted and cannot be ticked again" do
    old = make_quest(starts_on: D[8], title: "Old", difficulty: "easy")
    earlier_project = make_project(@teen, name: "Earlier", hackatime: "earlier")
    code(@teen, D[8], 3600, hackatime: "earlier")
    earlier_ship = submit_ship(earlier_project)
    ShipQuest.create!(ship: earlier_ship, quest: old, user: @teen, confirmed_at: Time.current)
    ShipQuest.create!(ship: @ship, quest: old, user: @teen)

    as_admin(@admin)
    get "/admin/ships/#{@ship.id}"
    assert_match "Counted on an earlier ship", response.body
    assert_select "input#confirm-quest-#{old.id}[disabled]"

    patch "/admin/ships/#{@ship.id}/approve", params: { confirmed_quest_ids: [ old.id.to_s ] }
    assert_equal 0, CoinTransaction.where(kind: "quest_reward").count
  end
end
