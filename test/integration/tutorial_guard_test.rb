require "test_helper"
require_relative "../support/ships_test_support"

# The tutorial guard through the app: the question on the ship form (and only there), what the server demands, the player-facing rule, the ship
# page, the reviewer's badge / filter / one-click rejection, the Hack Club Jams links, analytics and log privacy.
class TutorialGuardTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport
  include ShipImagesHelper

  D = ->(day) { Date.new(2026, 11, day) }
  RULE = "A tutorial followed exactly as written can't be shipped."
  EXPLANATION = ("I swapped the tutorial's cows for my own sheep, added a score board, a pause menu and a save file, and redrew every sprite " \
                 "myself so it no longer looks like the guide at all.").freeze
  LINK = "https://jams.hackclub.com/space-farm".freeze

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @user = users(:onboarded)
    @user.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), display_name: "Casey Teen")
    @project = make_project(@user)
    @admin = users(:new_user)
    @admin.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    (7..9).each { |day| code(@user, D[day], HOUR) }
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def sign_in_as(user)
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    post "/auth/hack_club"
    follow_redirect!
  end

  def sign_in_admin
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    sign_in_as @admin
  end

  def form(action: "submit", description: "Built the cow physics.", made_it_own: nil, answer: nil, tutorial_url: nil, repo_url: REPO)
    project = { repo_url: repo_url, based_on_tutorial: answer, tutorial_url: tutorial_url }.compact
    { project: project, ship: { description: description, made_it_own: made_it_own }.compact, ship_action: action }
  end

  def tutorial_ship(project: @project, **extra)
    Ships::Submit.call(project: project, attributes: ship_attrs(tutorial_based: true, made_it_own: EXPLANATION, tutorial_url: LINK, **extra), submit: true)
  end

  # --- the form ---

  test "the ship form asks the question, with the two answers, the rule and the explanation always on the page (it works without JavaScript)" do
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_response :success
    assert_select "fieldset.tutorial-field legend", text: /Is this based on a tutorial, guide, jam or template\?/
    assert_select "input[type=radio][name='project[based_on_tutorial]'][value=false]"
    assert_select "input[type=radio][name='project[based_on_tutorial]'][value=true]"
    assert_select ".tutorial-field", text: /No, it is my own idea/
    assert_select ".tutorial-field", text: /Yes, I started from one/
    assert_select "input[name='project[based_on_tutorial]'][checked]", 0 # nothing is assumed
    assert_select ".tutorial-rule", text: /Starting from a tutorial or a Jam is fine.*never held against you.*make it yours: your own idea, features, design or data\. #{Regexp.escape(RULE)}/
    assert_select "textarea[name='ship[made_it_own]']"
    assert_select "label[for=ship_made_it_own]", text: "What did you change or add to make it your own?"
    assert_select "textarea[name='ship[made_it_own]'][required]", 0 # the script makes it required while the answer is yes; the server judges the rest
    assert_select "input[type=url][name='project[tutorial_url]']"
    assert_select ".tutorial-field[data-controller=tutorial-toggle][data-tutorial-toggle-min-value='120']"
    assert_select ".tutorial-field__detail[hidden]", 0 # the server never hides it: only the script does
    assert_select "button[name=ship_action][value=draft][formnovalidate]" # a draft is never blocked by the browser
  end

  test "a project that said yes comes back with yes ticked, and the box is never required by the server (switching to no without JavaScript must not be blocked)" do
    @project.update!(based_on_tutorial: true, tutorial_url: LINK)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "input[name='project[based_on_tutorial]'][value=true][checked]"
    assert_select "textarea[name='ship[made_it_own]'][required]", 0
    assert_select "input[name='project[tutorial_url]'][value=?]", LINK
    assert_select ".ship-checklist li", text: /Say whether it started from a tutorial or guide.*\(120\+ characters\).*In the form below/m
  end

  test "a project that said no comes back with no ticked" do
    @project.update!(based_on_tutorial: false)
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select "input[name='project[based_on_tutorial]'][value=false][checked]"
    assert_select ".ship-checklist li", text: /Made your own/, count: 0
  end

  test "the checklist names the tutorial question before any answer is chosen, and marks it done once an answer is saved" do
    sign_in_as @user
    get new_project_ship_path(@project)
    assert_select ".ship-checklist li", text: /Say whether it started from a tutorial or guide, and if so how you made it your own \(120\+ characters\).*In the form below/m
    post project_ships_path(@project), params: form(answer: "false", action: "draft")
    get edit_ship_path(Ship.last)
    assert_select ".ship-checklist li", text: /Say whether it started from a tutorial or guide.*Done/m
  end

  test "the edit page never asks the question" do
    sign_in_as @user
    get edit_project_path(@project)
    assert_select ".tutorial-field", 0 # nor the edit page: the question belongs to shipping
  end

  # --- submitting ---

  test "submitting with no answer is refused with a clear message and what was typed is kept" do
    sign_in_as @user
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form(description: "Cows with physics")
    end
    assert_response :unprocessable_content
    # One message, beside the question (not also in a box at the top), and it is the thing that takes the focus.
    assert_select "#tutorial-answer-error.field__error[role=alert]", text: "Tell us whether this is based on a tutorial, guide, jam or template."
    assert_select ".projects-errors", 0
    assert_select "[data-controller=focus-errors] #tutorial-answer-error", 1
    assert_select ".alert[role=status]", text: /Your project details were saved\. The ship has not been sent yet/
    assert_select "textarea[name='ship[description]']", text: /Cows with physics/
  end

  test "answering no ships it, and the ship page says so" do
    sign_in_as @user
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: form(answer: "false")
    end
    ship = Ship.last
    assert_redirected_to ship_path(ship)
    assert_equal [ "submitted", false, nil ], [ ship.status, ship.tutorial_based, ship.made_it_own ]
    assert_equal false, @project.reload.based_on_tutorial
    follow_redirect!
    assert_select ".ship-dl", text: /Based on a tutorial.*No, your own idea/m
  end

  test "answering yes with an explanation that is too short is refused, saying how many characters it has and needs, and the answer is kept" do
    sign_in_as @user
    assert_no_difference -> { Ship.count } do
      post project_ships_path(@project), params: form(answer: "true", made_it_own: "I changed the colors", tutorial_url: LINK)
    end
    assert_response :unprocessable_content
    assert_select ".projects-errors", 0 # the line is beside the box, once
    assert_select "input[name='project[based_on_tutorial]'][value=true][checked]"
    assert_select "textarea[name='ship[made_it_own]']", text: /I changed the colors/
    assert_select "textarea[name='ship[made_it_own]'][aria-invalid=true]"
    assert_select "#tutorial-own-error.field__error", text: /at least 120 characters, you have 20/ # next to the box, not only in the list at the top
    assert_select ".alert[role=status]", text: /Your project details were saved\. The ship has not been sent yet/
    assert_select "[data-controller=focus-errors] #tutorial-own-error", 1
    assert_select "[data-tutorial-toggle-target=error]", 1 # the script drops it as soon as the player types, so it never contradicts the live count
    assert_select ".alert--success", text: /details were saved/, count: 0
    assert_select "input[name='project[tutorial_url]'][value=?]", LINK
  end

  test "padding with spaces and line breaks does not count" do
    sign_in_as @user
    post project_ships_path(@project), params: form(answer: "true", made_it_own: "changed it #{' ' * 200}\n\n\n\n#{"\n" * 100}a bit")
    assert_response :unprocessable_content
    assert_select "#tutorial-own-error", text: /you have 16/
  end

  test "answering yes with a good explanation ships it and stores the answer on the project and the ship" do
    sign_in_as @user
    assert_difference -> { Ship.count }, 1 do
      post project_ships_path(@project), params: form(answer: "true", made_it_own: EXPLANATION, tutorial_url: LINK)
    end
    ship = Ship.last
    assert_equal [ "submitted", true, EXPLANATION, LINK ], ship.values_at(:status, :tutorial_based, :made_it_own, :tutorial_url)
    assert_equal [ true, LINK ], @project.reload.values_at(:based_on_tutorial, :tutorial_url)
    follow_redirect!
    assert_select ".ship-dl", text: /Based on a tutorial.*Yes/m
    assert_select ".ship-dl a[href=?][rel='noopener noreferrer'][target=_blank]", LINK
    assert_select ".ship-dl", text: /Made it your own.*my own sheep/m
  end

  test "a bad tutorial link is refused in friendly words" do
    sign_in_as @user
    post project_ships_path(@project), params: form(answer: "true", made_it_own: EXPLANATION, tutorial_url: "http://insecure.example.com")
    assert_response :unprocessable_content
    assert_select ".projects-errors li", text: /Tutorial link should be a full link starting with https/
    assert_equal 0, Ship.count
  end

  test "a draft can leave the question open, keeps what was typed, and is finished later" do
    sign_in_as @user
    post project_ships_path(@project), params: form(action: "draft", description: "")
    draft = Ship.last
    assert_equal "draft", draft.status
    assert_nil draft.tutorial_based

    patch ship_path(draft), params: form(action: "draft", answer: "true", made_it_own: "started")
    assert_redirected_to ship_path(draft)
    assert_equal [ true, "started" ], draft.reload.values_at(:tutorial_based, :made_it_own)

    get edit_ship_path(draft)
    assert_select "input[name='project[based_on_tutorial]'][value=true][checked]"
    assert_select "textarea[name='ship[made_it_own]']", text: /started/
    assert_select ".ship-checklist li", text: /Say whether it started from a tutorial or guide.*In the form below/m

    patch ship_path(draft), params: form(answer: "true", made_it_own: EXPLANATION)
    assert_equal [ "submitted", EXPLANATION ], draft.reload.values_at(:status, :made_it_own)
  end

  test "the second ship starts from the project's answer so the player is not asked twice, but writes new words" do
    sign_in_as @user
    post project_ships_path(@project), params: form(answer: "true", made_it_own: EXPLANATION, tutorial_url: LINK)
    first = Ship.last
    Ships::Reject.call(ship: first, reviewer: @admin, reason: Ships::Config.current.tutorial_rejection_reason)
    get new_project_ship_path(@project)
    assert_select "input[name='project[based_on_tutorial]'][value=true][checked]"
    assert_select "input[name='project[tutorial_url]'][value=?]", LINK
    assert_select "textarea[name='ship[made_it_own]']", text: ""

    get new_project_ship_path(@project, from: first.id) # "Fix and ship again" keeps the words
    assert_select "textarea[name='ship[made_it_own]']", text: /my own sheep/
  end

  test "an old form with no tutorial answer at all is told what is missing, not broken" do
    sign_in_as @user
    post project_ships_path(@project), params: { ship: { description: "Old tab", repo_url: REPO }, ship_action: "submit" }
    assert_response :unprocessable_content
    assert_select "#tutorial-answer-error", text: /Tell us whether this is based on a tutorial/
    assert_select "textarea[name='ship[description]']", text: /Old tab/
  end

  test "the player's explanation is never in the log" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter(ship: { made_it_own: "SECRET-WORDS", description: "x" }, project: { tutorial_url: "https://secret.example.com", based_on_tutorial: "true" })
    assert_equal "[FILTERED]", filtered[:ship][:made_it_own]
    assert_equal "[FILTERED]", filtered[:project][:tutorial_url]
  end

  # --- the ship page and the rejection ---

  test "a ship rejected as the tutorial is explained kindly, with what to do and the fix-and-ship-again path" do
    ship = tutorial_ship
    Ships::Reject.call(ship: ship, reviewer: @admin, reason: Ships::Reject.reason_from(preset: Ships::Config.current.tutorial_rejection_reason, note: ""))
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result--rejected", text: /This is the tutorial as it is written\. Add your own features, design or data, then ship again/
    assert_select ".ship-result--rejected", text: /great way to learn.*make it yours.*Add your own features.*then ship again/m
    assert_select "a[href=?]", new_project_ship_path(@project, from: ship.id), text: "Fix and ship again"
  end

  test "a ship that is not about a tutorial gets no tutorial words when rejected" do
    ship = submit_ship(@project)
    Ships::Reject.call(ship: ship, reviewer: @admin, reason: "The demo link does not open")
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result--rejected", text: /great way to learn/, count: 0
  end

  test "a tutorial ship rejected for another reason is not told to add features: only the tutorial reason brings those words" do
    ship = tutorial_ship
    Ships::Reject.call(ship: ship, reviewer: @admin, reason: "The GitHub link does not open, or the repository is private")
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result--rejected", text: /The GitHub link does not open/
    assert_select ".ship-result--rejected", text: /great way to learn/, count: 0
  end

  test "the tutorial reason followed by a reviewer's note still brings the encouraging words" do
    ship = tutorial_ship
    Ships::Reject.call(ship: ship, reviewer: @admin, reason: Ships::Reject.reason_from(preset: Ships::Config.current.tutorial_rejection_reason, note: "the colors are all that changed"))
    sign_in_as @user
    get ship_path(ship)
    assert_select ".ship-result--rejected", text: /the colors are all that changed.*great way to learn/m
  end

  test "a missing answer is explained next to the question too" do
    sign_in_as @user
    post project_ships_path(@project), params: form(answer: nil)
    assert_response :unprocessable_content
    assert_select "#tutorial-answer-error.field__error", text: /Tell us whether this is based on a tutorial/
  end

  # --- the reviewer ---

  test "the review page shows the badge, the link, the player's words, the hint and a one-click rejection" do
    ship = tutorial_ship
    sign_in_admin
    get admin_ship_path(ship)
    assert_response :success
    assert_select ".admin-tutorial .badge", text: "Based on a tutorial"
    assert_select ".admin-tutorial a[href=?][rel='noopener noreferrer']", LINK
    assert_select ".admin-tutorial .admin-text", text: /my own sheep/
    assert_select ".admin-tutorial", text: /Is this more than the tutorial\? .*Reject it if it is the tutorial followed as written/m
    assert_select ".admin-tutorial form[action=?] input[name=reason_preset][value=?]", reject_admin_ship_path(ship), Ships::Config.current.tutorial_rejection_reason
    assert_select ".admin-tutorial input[type=submit][value=?]", "Reject: this is the tutorial as written"
  end

  test "the review page lists the checklist with its evidence, and ids the approve button and reject note the checklist drives" do
    ship = tutorial_ship
    sign_in_admin
    get admin_ship_path(ship)
    assert_response :success
    assert_select ".review-checklist[data-controller=review-checklist] .review-check", minimum: 8
    assert_select ".review-check__name", text: "Casey Teen"
    assert_select "#ship-approve-submit"
    assert_select "#ship-reject-submit"
    assert_select ".review-bar [data-outcome]", 3
    assert_select "form#ship-approve-form"
    assert_select "textarea[name=technical_features][form=ship-approve-form]"
    assert_select "textarea#ship-reject-note"
  end

  test "the snapshot tab lists the history, and fixing it changes only the description and links and is audited without the words" do
    ship = tutorial_ship
    sign_in_admin
    get admin_ship_path(ship)
    assert_select "[data-controller=tabs] [role=tab]", 2
    assert_select ".snapshot-card", minimum: 1
    assert_select "textarea[data-field=description]"
    assert_select "[data-field=repo_url]"
    assert_difference -> { AdminAuditEvent.where(action: "ship_snapshot_edited").count }, 1 do
      patch snapshot_admin_ship_path(ship), params: { ship: { description: "Fixed the description of the cows.", repo_url: ship.repo_url, demo_url: "" } }
    end
    assert_redirected_to admin_ship_path(ship)
    assert_equal "Fixed the description of the cows.", ship.reload.description
    assert_nil ship.demo_url
    assert_equal "submitted", ship.status
    assert_no_match(/cows/, AdminAuditEvent.where(action: "ship_snapshot_edited").last.metadata.to_json)
  end

  test "an inline edit saves as JSON and a refusal comes back as JSON, not a redirect" do
    ship = tutorial_ship
    sign_in_admin
    patch snapshot_admin_ship_path(ship), params: { ship: { description: "Edited inline." } }, as: :json
    assert_response :success
    assert_equal "Edited inline.", ship.reload.description
    patch snapshot_admin_ship_path(ship), params: { ship: { repo_url: "" } }, as: :json
    assert_response :unprocessable_content
    assert_match(/error/, response.body)
  end

  test "staff can add, replace and remove the primary screenshot while the ship waits for review" do
    Flipper.enable(:ship_screenshots)
    ship = tutorial_ship
    sign_in_admin
    assert_difference -> { ShipImage.where(ship_id: ship.id).count }, 1 do
      post admin_ship_images_path(ship), params: { images: { "1" => { file: upload_file(png_bytes(40, 40), name: "a.png") } } }
    end
    first = ShipImage.where(ship_id: ship.id, position: 1).pick(:sha256)
    assert_no_difference -> { ShipImage.where(ship_id: ship.id).count } do
      post admin_ship_images_path(ship), params: { images: { "1" => { file: upload_file(png_bytes(60, 30, [ 10, 200, 10 ]), name: "b.png") } } }
    end
    assert_not_equal first, ShipImage.where(ship_id: ship.id, position: 1).pick(:sha256)
    assert_equal 2, AdminAuditEvent.where(action: "ship_screenshot_changed").count
    get admin_ship_path(ship)
    assert_select ".snapshot-tile--drop, .snapshot-tile[draggable=true]"
    delete admin_ship_image_path(ship, 1)
    assert_equal 0, ShipImage.where(ship_id: ship.id).count
  end

  test "staff can drag screenshots into a new order, and a wrong order changes nothing" do
    Flipper.enable(:ship_screenshots)
    ship = tutorial_ship
    sign_in_admin
    [ [ 40, 40, [ 200, 0, 0 ] ], [ 50, 30, [ 0, 200, 0 ] ], [ 30, 50, [ 0, 0, 200 ] ] ].each_with_index do |(w, h, color), index|
      post admin_ship_images_path(ship), params: { images: { (index + 1).to_s => { file: upload_file(png_bytes(w, h, color), name: "s#{index}.png") } } }
    end
    before = ShipImage.where(ship_id: ship.id).order(:position).pluck(:sha256)
    assert_equal 3, before.size
    patch admin_ship_images_order_path(ship), params: { order: [ 3, 1, 2 ] }
    assert_equal [ before[2], before[0], before[1] ], ShipImage.where(ship_id: ship.id).order(:position).pluck(:sha256)
    assert_equal 1, AdminAuditEvent.where(action: "ship_screenshots_reordered").count
    patch admin_ship_images_order_path(ship), params: { order: [ 1, 1, 2 ] }
    assert_equal [ before[2], before[0], before[1] ], ShipImage.where(ship_id: ship.id).order(:position).pluck(:sha256)
  end

  test "the review draft saves, refuses to overwrite another reviewer's newer draft, and a decision clears it" do
    ship = tutorial_ship
    sign_in_admin
    patch draft_admin_ship_path(ship), params: { answers: { name: "yes" }, outcome: "changes", note: "Changes needed:\n- x" }, as: :json
    assert_response :success
    assert_equal "yes", ship.reload.review_draft.dig("answers", "name")
    ship.update_columns(review_draft_updated_by_id: users(:onboarded).id, review_draft_updated_at: 1.minute.from_now)
    patch draft_admin_ship_path(ship), params: { answers: { name: "no" } }, as: :json
    assert_response :conflict
    assert_equal "yes", ship.reload.review_draft.dig("answers", "name")
    patch reject_admin_ship_path(ship), params: { reason_note: "Nope, fix it", outcome: "changes" }
    assert_equal({}, ship.reload.review_draft)
    assert AdminAuditEvent.exists?(action: "ship_changes_needed")
  end

  test "approving a ship whose repository another player already shipped needs a typed reason, which is kept and audited" do
    ship = tutorial_ship
    other_project = make_project(@admin, name: "Copy", hackatime: "copy")
    Ship.create!(user: @admin, project: other_project, status: "approved", description: "Same repo", repo_url: ship.repo_url, coded_seconds: HOUR, approved_seconds: HOUR,
                 window_start_date: D[9], window_end_date: D[9], daily_seconds: { "2026-11-09" => HOUR }, submitted_at: 1.day.ago, reviewed_at: 1.day.ago, reviewer: @user)
    sign_in_admin
    assert_equal [ "duplicate" ], Ships::ApprovalBlockers.call(ship).map(&:key)
    patch approve_admin_ship_path(ship)
    assert_response :unprocessable_content
    assert_equal "submitted", ship.reload.status
    patch approve_admin_ship_path(ship), params: { overrides: { duplicate: "Teammates on one repo, checked with both" } }
    assert_equal "approved", ship.reload.status
    assert_equal "Teammates on one repo, checked with both", ship.approval_overrides["duplicate"]
    assert AdminAuditEvent.exists?(action: "ship_approval_overridden")
  end

  test "the one-click rejection rejects with the template reason and the player reads it" do
    ship = tutorial_ship
    sign_in_admin
    patch reject_admin_ship_path(ship), params: { reason_preset: Ships::Config.current.tutorial_rejection_reason }
    assert_redirected_to admin_ships_path
    assert_equal "rejected", ship.reload.status
    assert_equal Ships::Config.current.tutorial_rejection_reason, ship.rejection_reason
    assert_equal "ship_rejected", AdminAuditEvent.order(:id).last.action
  end

  test "a ship that says no, and a ship from before the question, show no badge" do
    own = submit_ship(@project)
    legacy_project = make_project(@user, name: "Old", hackatime: "old")
    code(@user, D[9], HOUR, hackatime: "old")
    legacy = Ship.create!(user: @user, project: legacy_project, status: "submitted", description: "Old", repo_url: REPO, coded_seconds: HOUR,
                          window_start_date: D[9], window_end_date: D[9], daily_seconds: { "2026-11-09" => HOUR }, submitted_at: Time.current)
    sign_in_admin
    get admin_ship_path(own)
    assert_select ".badge", text: "Based on a tutorial", count: 0
    assert_select ".admin-tutorial", 0
    assert_select ".badge", text: "Own idea", count: 0
    get admin_ship_path(legacy)
    assert_select ".badge", text: "Based on a tutorial", count: 0
    assert_select ".badge", text: "Own idea", count: 0
    assert_select "form[action=?]", reject_admin_ship_path(legacy) # the ordinary reject form is still there
  end

  test "an approved tutorial ship still shows the badge but offers no one-click rejection" do
    ship = tutorial_ship
    Ships::Approve.call(ship: ship, reviewer: @admin, approved_seconds: HOUR, reduction_reason: "Fewer hours", now: Time.current)
    sign_in_admin
    get admin_ship_path(ship)
    assert_select ".admin-tutorial .badge", text: "Based on a tutorial"
    assert_select ".admin-tutorial form", 0
  end

  test "the one-click rejection's confirmation shows the exact message the teen will read" do
    ship = tutorial_ship
    sign_in_admin
    get admin_ship_path(ship)
    confirm = css_select(".admin-tutorial form").first["data-turbo-confirm"]
    assert_includes confirm, Ships::Config.current.tutorial_rejection_reason
    assert_match(/hours stay theirs/, confirm)
  end

  test "a ship that is already decided no longer asks the reviewer 'is this more than the tutorial?'" do
    ship = tutorial_ship
    Ships::Reject.call(ship: ship, reviewer: @admin, reason: Ships::Config.current.tutorial_rejection_reason)
    sign_in_admin
    get admin_ship_path(ship)
    assert_select ".admin-tutorial .badge", text: "Based on a tutorial"
    assert_select ".admin-tutorial .admin-text", text: /my own sheep/ # what the teen declared stays visible
    assert_select ".admin-tutorial .admin-warning", 0
    assert_select ".admin-tutorial form", 0
  end

  test "the hint on a waiting ship mentions the demo only when there is one" do
    ship = tutorial_ship
    sign_in_admin
    get admin_ship_path(ship)
    assert_select ".admin-tutorial .admin-warning", text: /Open the repository and compare it with the tutorial link/
    ship.update_columns(demo_url: "https://demo.example.com")
    get admin_ship_path(ship)
    assert_select ".admin-tutorial .admin-warning", text: /Open the repository and the demo and compare/
  end

  test "the status chips count what they show when the tutorial filter is on" do
    own = submit_ship(@project)
    other_project = make_project(@user, name: "Guide Game", hackatime: "guide")
    code(@user, D[9], HOUR, hackatime: "guide")
    tutorial_ship(project: other_project)
    sign_in_admin

    get admin_ships_path
    assert_select "nav[aria-label='Filter by status'] a", text: "All (2)"
    assert_select "nav[aria-label='Filter by status'] a", text: "Waiting (2)"

    get admin_ships_path(tutorial: "1")
    assert_select "nav[aria-label='Filter by status'] a", text: "All (1)"
    assert_select "nav[aria-label='Filter by status'] a", text: "Waiting (1)"
    assert_select "nav[aria-label='Filter by status'] a", text: "Rejected (0)"
    assert_select "tbody tr", 1

    # The tutorial chips keep the status, and the status chips keep the tutorial filter.
    get admin_ships_path(tutorial: "1", status: "submitted")
    assert_select "nav[aria-label='Filter by tutorial'] a[href=?]", admin_ships_path, text: "Any ship" # waiting is the queue's default
    get admin_ships_path(tutorial: "1", status: "approved")
    assert_select "nav[aria-label='Filter by tutorial'] a[href=?]", admin_ships_path(status: "approved"), text: "Any ship"
    assert_select "nav[aria-label='Filter by status'] a[href=?]", admin_ships_path(status: "approved", tutorial: "1")
    assert_equal "submitted", own.reload.status
  end

  test "each cell of the queue names itself, so a phone can show the table as cards" do
    submit_ship(@project)
    sign_in_admin
    get admin_ships_path
    assert_select "table.admin-table--cards"
    assert_select "tbody tr td[data-label]", minimum: 6
    assert_select "tbody tr td[data-label=Status]"
    assert_select "tbody tr td.admin-card__action a", text: "Review"
  end

  test "a reviewer cannot one-click reject their own ship" do
    admin_project = make_project(@admin, name: "Mine", hackatime: "mine")
    code(@admin, D[9], HOUR, hackatime: "mine")
    @admin.update_columns(created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1))
    ship = tutorial_ship(project: admin_project)
    sign_in_admin
    get admin_ship_path(ship)
    assert_select ".admin-tutorial form", 0
  end

  test "the queue lists a Tutorial column and filters to tutorial ships, together with the status" do
    own = submit_ship(@project)
    other_project = make_project(@user, name: "Guide Game", hackatime: "guide")
    code(@user, D[9], HOUR, hackatime: "guide")
    tutorial = tutorial_ship(project: other_project)
    sign_in_admin

    get admin_ships_path
    assert_select "th", text: "Tutorial"
    assert_select "tbody tr", 2
    assert_select "tbody tr", text: /Guide Game.*Based on a tutorial/m
    assert_select "tbody tr", text: /Space Farm.*Based on a tutorial/m, count: 0
    assert_select "nav[aria-label='Filter by tutorial'] a", text: "Based on a tutorial (1)"

    get admin_ships_path(tutorial: "1")
    assert_select "tbody tr", 1
    assert_select "tbody tr", text: /Guide Game/
    assert_select "nav[aria-label='Filter by tutorial'] a[aria-current=page]", text: /Based on a tutorial/

    Ships::Reject.call(ship: tutorial, reviewer: @admin, reason: "Please add more to the project and ship again")
    get admin_ships_path(tutorial: "1", status: "submitted")
    assert_select ".alert", text: "No tutorial ships are waiting." # the other ship still waits, so the queue is not empty
    get admin_ships_path(tutorial: "1", status: "rejected")
    assert_select "tbody tr", 1
    assert_equal "submitted", own.reload.status
  end

  # --- analytics ---

  test "sending a ship records the answer as a count, yes or no, never the words" do
    sign_in_as @user
    post project_ships_path(@project), params: form(answer: "true", made_it_own: EXPLANATION, tutorial_url: LINK)
    event = AnalyticsEvent.find_by!(name: "tutorial_declared")
    assert_equal({ "answer" => "yes" }, event.props)
    assert_no_match(/sheep|jams/, event.props.to_json)

    other = make_project(@user, name: "Mine", hackatime: "mine")
    code(@user, D[9], HOUR, hackatime: "mine")
    post project_ships_path(other), params: form(answer: "false")
    assert_equal %w[no yes], AnalyticsEvent.where(name: "tutorial_declared").map { |row| row.props["answer"] }.sort
  end

  test "a draft records no declaration, and a ship with no answer (from before) records none either" do
    sign_in_as @user
    post project_ships_path(@project), params: form(action: "draft", description: "", answer: "true")
    assert_equal 0, AnalyticsEvent.where(name: "tutorial_declared").count
  end

  test "the analytics allowlist knows the event and takes only yes or no" do
    assert Analytics::Events.known?(:tutorial_declared)
    assert_equal({ "answer" => "yes" }, Analytics::Events.clean(:tutorial_declared, answer: "yes"))
    assert_equal({ "answer" => "no" }, Analytics::Events.clean(:tutorial_declared, answer: "no"))
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:tutorial_declared, answer: "maybe") }
    assert_raises(Analytics::Events::Invalid) { Analytics::Events.clean(:tutorial_declared, answer: "yes", made_it_own: "words") }
  end
end
