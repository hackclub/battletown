require "test_helper"
require_relative "../../support/ships_test_support"

# Ships::Submit and the tutorial guard: the answer is needed to send a ship for review, a draft may leave it open, the project remembers it, and each
# ship keeps its own snapshot so editing the project later never rewrites history.
class Ships::TutorialSubmitTest < ActiveSupport::TestCase
  include ShipsTestSupport

  D = ->(day) { Date.new(2026, 11, day) }
  EXPLANATION = ("I swapped the tutorial's cows for my own sheep, added a score board, a pause menu and a save file, and redrew every sprite " \
                 "myself so it no longer looks like the guide at all.").freeze

  setup do
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    @project = make_project(@user)
    code(@user, D[9], 3 * HOUR)
  end

  def call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play" }, submit: true, ship: nil, **attributes)
    Ships::Submit.call(project: @project, ship: ship, attributes: { description: "Built it", demo_url: "https://example.com/play" }.merge(attributes), submit: submit, project_attributes: project_attributes)
  end

  test "sending a ship with no answer is refused with a clear message, and nothing is created" do
    assert_no_difference -> { Ship.count } do
      ship = call
      assert_not ship.persisted?
      assert_equal [ "Tell us whether this is based on a tutorial, guide, jam or template." ], ship.errors[:tutorial_based]
    end
    assert_equal REPO, @project.reload.repo_url # the details that were valid are kept
  end

  test "a draft may leave the question unanswered" do
    ship = call(submit: false)
    assert ship.persisted?
    assert_equal "draft", ship.status
    assert_nil ship.tutorial_based
    assert_nil @project.reload.based_on_tutorial
  end

  test "an answer of no is stored on the project and snapshotted on the ship" do
    ship = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "false", tutorial_url: "" })
    assert ship.persisted?, ship.errors.full_messages.to_sentence
    assert_equal "submitted", ship.status
    assert_equal false, ship.tutorial_based
    assert_nil ship.made_it_own
    assert_equal false, @project.reload.based_on_tutorial
  end

  test "a yes needs the explanation, and keeps it with the link on the ship and the link on the project" do
    short = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: "I changed the colors")
    assert_not short.persisted?
    assert_match(/at least 120 characters, you have 20/, short.errors[:made_it_own].to_sentence)
    assert_equal true, @project.reload.based_on_tutorial # the answer is remembered even though the ship was not sent

    ship = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: EXPLANATION)
    assert ship.persisted?, ship.errors.full_messages.to_sentence
    assert_equal [ true, EXPLANATION, "https://jams.hackclub.com/space" ], ship.reload.values_at(:tutorial_based, :made_it_own, :tutorial_url)
    assert_equal "https://jams.hackclub.com/space", @project.reload.tutorial_url
  end

  test "a bad tutorial link stops the whole save and says so" do
    ship = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "http://insecure.example.com" }, made_it_own: EXPLANATION)
    assert_not ship.persisted?
    assert_nil @project.reload.based_on_tutorial
    assert_equal [ "should be a full link starting with https://" ], @project.errors[:tutorial_url] if @project.errors.any?
  end

  test "a draft keeps what was typed, and is sent later with the answer from the project" do
    draft = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: "started", submit: false)
    assert_equal [ "draft", true, "started" ], [ draft.status, draft.tutorial_based, draft.made_it_own ]
    sent = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: EXPLANATION, ship: draft)
    assert_equal draft.id, sent.id
    assert_equal "submitted", sent.reload.status
    assert_equal EXPLANATION, sent.made_it_own
  end

  test "switching to no on a draft clears the explanation and the link" do
    draft = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: EXPLANATION, submit: false)
    sent = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "false", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: EXPLANATION, ship: draft)
    assert_equal [ "submitted", false, nil, nil ], sent.reload.values_at(:status, :tutorial_based, :made_it_own, :tutorial_url)
    assert_nil @project.reload.tutorial_url
  end

  test "a project's earlier answer fills a ship sent with no answer of its own, and editing the project later does not rewrite the ship" do
    @project.update!(based_on_tutorial: false)
    ship = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play" })
    assert ship.persisted?, ship.errors.full_messages.to_sentence
    assert_equal false, ship.tutorial_based

    @project.update!(based_on_tutorial: true, tutorial_url: "https://jams.hackclub.com/later")
    assert_equal [ false, nil ], ship.reload.values_at(:tutorial_based, :tutorial_url) # the snapshot did not move
  end

  test "a project that says yes cannot be sent without words, even when the call sent no answer at all" do
    @project.update!(based_on_tutorial: true)
    ship = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play" })
    assert_not ship.persisted?
    assert_match(/make it your own/, ship.errors[:made_it_own].to_sentence)
  end

  test "the second ship asks again but starts from the project's answer, and each ship keeps its own text" do
    first = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: EXPLANATION)
    Ships::RequestChanges.call(ship: first, reviewer: users(:new_user), todos: [ Ships::Config.current.tutorial_rejection_reason ])
    second = call(project_attributes: { repo_url: REPO, demo_url: "https://example.com/play", based_on_tutorial: "true", tutorial_url: "https://jams.hackclub.com/space" }, made_it_own: "#{EXPLANATION} And now it has online scores.")
    assert second.persisted?, second.errors.full_messages.to_sentence
    assert_equal EXPLANATION, first.reload.made_it_own
    assert_match(/online scores/, second.reload.made_it_own)
  end

  test "ships from before the question have no answer and no explanation" do
    legacy = Ship.create!(user: @user, project: @project, status: "submitted", description: "Old", repo_url: REPO, coded_seconds: 3600,
                          window_start_date: D[9], window_end_date: D[9], daily_seconds: { "2026-11-09" => 3600 }, submitted_at: Time.current)
    assert_nil legacy.tutorial_based
    assert_nil legacy.made_it_own
    assert_nil legacy.tutorial_url
  end
end
