require "test_helper"
require_relative "../support/ships_test_support"

# The review queue after Save Point's: Review next, a soft claim (being reviewed by), Skip, Previous / Next, and the next ship after a decision.
class AdminReviewQueueTest < ActionDispatch::IntegrationTest
  include ShipsTestSupport

  NOW = Time.utc(2026, 11, 20, 12)

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @detailed = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @amy = users(:onboarded).tap { |user| user.update_columns(display_name: "Amy Staff") }
    @ben = User.create!(hca_uid: "ident!queue-ben", display_name: "Ben Staff")
    ENV["ADMIN_HCA_UIDS"] = [ @amy.hca_uid, @ben.hca_uid ].join(",")
    # Oldest first: a, b, c.
    @a, @b, @c = [ 3, 2, 1 ].map.with_index { |days, n| a_ship("Ship #{%w[A B C][n]}", days: days) }
    # One repository each: another player's ship on the same one is an approval blocker (Ships::ApprovalBlockers).
    [ @a, @b, @c ].each_with_index { |ship, n| ship.update_columns(repo_url: "https://github.com/octo/queue-#{n}") }
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @detailed
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  def a_ship(name, days:, owner: nil, status: "submitted")
    owner ||= User.create!(hca_uid: "ident!queue-teen-#{SecureRandom.hex(4)}", display_name: "Teen of #{name}")
    project = Project.create!(user: owner, name: name, kind: "game")
    extra = status == "approved" ? { approved_seconds: 3600, reviewed_at: NOW } : {}
    insert_ship_sql!(raw_ship_values(owner, project, status: status, coded_seconds: 3600, submitted_at: NOW - days.days, **extra))
    Ship.where(project_id: project.id).sole
  end

  # Each staff member in their own session (cookie jar).
  def session_for(user)
    open_session.tap do |session|
      OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
      session.post "/auth/hack_club"
      session.follow_redirect!
    end
  end

  def holder(ship) = ship.reload.claimed_by_id

  # --- access ---

  test "signed-out visitors and non-admins get the plain 404 on every queue action and no claim is made" do
    teen = User.create!(hca_uid: "ident!queue-teen-x", display_name: "Nosy", onboarded_at: NOW, onboarding_step: 4)
    [ nil, teen ].each do |user|
      session = user ? session_for(user) : open_session
      session.post "/admin/ships/next"
      assert_equal 404, session.response.status
      session.post "/admin/ships/#{@a.id}/skip"
      assert_equal 404, session.response.status
      session.post "/admin/ships/#{@a.id}/claim"
      assert_equal 404, session.response.status
      session.get "/admin/ships/#{@a.id}"
      assert_equal 404, session.response.status
    end
    assert_nil holder(@a)
  end

  # --- review next ---

  test "Review next opens the oldest waiting ship nobody holds, and claims it" do
    amy = session_for(@amy)
    travel_to(NOW) { amy.post "/admin/ships/next" }
    assert_equal "/admin/ships/#{@a.id}", URI(amy.response.location).path
    assert_equal @amy.id, holder(@a)

    ben = session_for(@ben)
    travel_to(NOW + 1.minute) { ben.post "/admin/ships/next" }
    assert_equal "/admin/ships/#{@b.id}", URI(ben.response.location).path, "Amy has A, so Ben gets B"
    travel_to(NOW + 1.minute) { ben.follow_redirect! }
    page = Nokogiri::HTML(ben.response.body)
    assert_equal 1, page.css(".review-queue__card[aria-current=true][href='/admin/ships/#{@b.id}']").size
    assert_equal 3, page.css(".review-queue__card").size
  end

  test "Review next never gives a reviewer their own ship, nor one they already hold" do
    own = a_ship("Amy's own", days: 9, owner: @amy)
    amy = session_for(@amy)
    travel_to(NOW) do
      amy.post "/admin/ships/next"
      assert_equal "/admin/ships/#{@a.id}", URI(amy.response.location).path
      amy.post "/admin/ships/next"
      assert_equal "/admin/ships/#{@b.id}", URI(amy.response.location).path
    end
    assert_nil holder(own)
    assert_equal @amy.id, holder(@a), "the first stays hers"
  end

  test "an empty queue says so, and a queue that is only held, skipped or own ships says why" do
    Ship.where(id: [ @a.id, @b.id, @c.id ]).update_all(status: "withdrawn")
    amy = session_for(@amy)
    travel_to(NOW) { amy.post "/admin/ships/next" }
    assert_equal "/admin/ships", URI(amy.response.location).path
    travel_to(NOW) { amy.follow_redirect! }
    assert_includes amy.response.body, "The queue is empty: no ship is waiting for review."
    assert_includes amy.response.body, "The queue is empty.</strong>"

    held = a_ship("Held", days: 3)
    skipped = a_ship("Skipped", days: 2)
    a_ship("Own", days: 1, owner: @amy)
    Ships::Claim.acquire(held, @ben, now: NOW)
    travel_to(NOW + 1.minute) do
      amy.post "/admin/ships/#{held.id}/skip" # held by Ben AND skipped: counted once, as Ben's
      amy.post "/admin/ships/#{skipped.id}/skip"
      amy.follow_redirect!
    end
    assert_includes amy.response.body, "Nothing left for you to review: 3 ships waiting (1 being reviewed by someone else, 1 skipped by you, and 1 your own)."
  end

  # --- the claim ---

  test "opening a ship from a link only shows it; the page's heartbeat claims it and release lets go" do
    amy = session_for(@amy)
    travel_to(NOW) { amy.get "/admin/ships/#{@a.id}" }
    assert_nil holder(@a), "loading the page claims nothing by itself"
    assert_equal 1, Nokogiri::HTML(amy.response.body).css("[data-controller~=review-presence]").size
    assert_includes amy.response.body, "/admin/ships/#{@a.id}/approve", "a ship nobody holds can still be decided"

    travel_to(NOW) { amy.post "/admin/ships/#{@a.id}/presence", as: :json }
    assert_equal @amy.id, holder(@a)
    assert_equal true, amy.response.parsed_body["held"]
    travel_to(NOW) { amy.post "/admin/ships/#{@a.id}/release" }
    assert_nil holder(@a)
    travel_to(NOW) { amy.post "/admin/ships/#{@a.id}/claim" }
    assert_equal @amy.id, holder(@a)
    travel_to(NOW) { amy.follow_redirect! }
    assert_includes amy.response.body, "You are reviewing this ship. Others see it as yours for 15 minutes."
  end

  test "a second tab never drops the first: Amy keeps ship A while she looks at B, Ben is not given A, and her reject goes through" do
    amy = session_for(@amy)
    ben = session_for(@ben)
    travel_to(NOW) do
      amy.post "/admin/ships/next" # A
      amy.get "/admin/ships/#{@b.id}" # comparing in another tab
      ben.post "/admin/ships/next"
      assert_equal "/admin/ships/#{@b.id}", URI(ben.response.location).path, "A is still Amy's"
      amy.patch "/admin/ships/#{@a.id}/reject", params: { reason_note: "Please add a README" }
    end
    assert_equal "rejected", @a.reload.status
    assert_equal "Please add a README", @a.rejection_reason
  end

  test "Start review on a ship someone else holds does not steal it; Take over does" do
    Ships::Claim.acquire(@a, @ben, now: NOW)
    amy = session_for(@amy)
    travel_to(NOW + 1.minute) { amy.post "/admin/ships/#{@a.id}/claim" }
    assert_equal @ben.id, holder(@a)
    travel_to(NOW + 1.minute) { amy.follow_redirect! }
    assert_includes amy.response.body, "Ben Staff has just started reviewing this ship."
    travel_to(NOW + 2.minutes) { amy.post "/admin/ships/#{@a.id}/claim", params: { take_over: "1" } }
    assert_equal @amy.id, holder(@a)
  end

  test "another admin sees who holds a ship and no decision forms; a decision from a stale page is refused and keeps what was typed" do
    amy = session_for(@amy)
    travel_to(NOW) { amy.post "/admin/ships/next" } # A
    ben = session_for(@ben)
    travel_to(NOW + 5.minutes) { ben.get "/admin/ships/#{@a.id}" }
    body = ben.response.body
    assert_includes body, "Being reviewed by Amy Staff"
    assert_includes body, "Their claim was last renewed 5 min ago."
    assert_not_includes body, "/admin/ships/#{@a.id}/approve"
    assert_not_includes body, "/admin/ships/#{@a.id}/reject"
    assert_not_includes body, "Start review"
    assert_includes body, "Take over this review"

    preset = Ships::Config.current.reject_reasons.first
    travel_to(NOW + 6.minutes) { ben.patch "/admin/ships/#{@a.id}/reject", params: { reason_preset: preset, reason_note: "Typed with care" } }
    assert_equal 422, ben.response.status
    assert_equal "submitted", @a.reload.status
    assert_equal @amy.id, @a.claimed_by_id
    body = ben.response.body
    assert_includes body, "Amy Staff is reviewing this ship right now, so nothing was changed. What you typed is kept below"
    assert_includes body, "Typed with care</textarea>"
    assert_match %r{<option selected="selected" value="#{Regexp.escape(ERB::Util.html_escape(preset))}">}, body
    assert_includes body, "/admin/ships/#{@a.id}/reject?take_over=1"
    assert_includes body, "Take over and reject"

    travel_to(NOW + 6.minutes) { ben.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "1.5", approved_hours_reason: "Idle" } }
    assert_equal 422, ben.response.status
    assert_includes ben.response.body, 'value="1.5"'

    travel_to(NOW + 7.minutes) { ben.patch "/admin/ships/#{@a.id}/reject?take_over=1", params: { reason_preset: preset, reason_note: "Typed with care" } }
    assert_equal "rejected", @a.reload.status
    assert_equal "#{preset}: Typed with care", @a.rejection_reason
    assert_equal @ben.id, @a.reviewer_id
  end

  test "the banner says when the claim was last renewed, and it stays theirs until 15 minutes after that" do
    ben = session_for(@ben)
    travel_to(NOW) { ben.post "/admin/ships/#{@a.id}/claim" }
    travel_to(NOW + 14.minutes) { ben.post "/admin/ships/#{@a.id}/claim" } # Keep it 15 more minutes
    amy = session_for(@amy)
    travel_to(NOW + 15.minutes) { amy.get "/admin/ships/#{@a.id}" }
    assert_includes amy.response.body, "Their claim was last renewed 1 min ago."
    assert_includes amy.response.body, "It stays theirs until <time datetime=\"#{(NOW + 29.minutes).iso8601}\">12:29 UTC</time>"
  end

  test "the holder decides as usual, and a lapsed claim stops nobody" do
    amy = session_for(@amy)
    travel_to(NOW) { amy.post "/admin/ships/next" } # A
    ben = session_for(@ben)
    travel_to(NOW + 16.minutes) { ben.patch "/admin/ships/#{@a.id}/reject", params: { reason_note: "Needs a README" } }
    assert_equal "rejected", @a.reload.status
    assert_equal @ben.id, holder(@b), "Ben's decision moved him on to B"
    travel_to(NOW + 16.minutes) { amy.post "/admin/ships/next" }
    assert_equal "/admin/ships/#{@c.id}", URI(amy.response.location).path
    travel_to(NOW + 17.minutes) { amy.patch "/admin/ships/#{@c.id}/reject", params: { reason_note: "Needs a README" } }
    assert_equal "rejected", @c.reload.status, "the holder decides"
  end

  test "viewing a decided ship claims nothing and shows no queue bar" do
    done = a_ship("Done", days: 5, status: "approved")
    amy = session_for(@amy)
    amy.get "/admin/ships/#{done.id}"
    assert_nil holder(done)
    assert_not_includes amy.response.body, "admin-queue"
  end

  test "Start again counts only skipped ships still waiting, and drops the others from the session" do
    amy = session_for(@amy)
    travel_to(NOW) do
      amy.post "/admin/ships/#{@a.id}/skip"
      amy.post "/admin/ships/#{@b.id}/skip"
    end
    Ship.where(id: @a.id).update_all(status: "withdrawn")
    travel_to(NOW) { amy.get "/admin/ships" }
    assert_includes amy.response.body, "Start again (1 skipped)"
    assert_equal [ @b.id ], amy.session[:skipped_ships]
  end

  test "the empty list says no tutorial ships wait when others do, and the queue is empty only when nothing waits" do
    amy = session_for(@amy)
    amy.get "/admin/ships", params: { tutorial: "1" }
    assert_includes amy.response.body, "No tutorial ships are waiting."
    assert_not_includes amy.response.body, "Nothing is waiting. The queue is empty."
    Ship.update_all(status: "withdrawn")
    amy.get "/admin/ships", params: { tutorial: "1" }
    assert_includes amy.response.body, "Nothing is waiting. The queue is empty."
  end

  test "every link to a ship page opts out of prefetch" do
    amy = session_for(@amy)
    amy.get "/admin/ships"
    links = amy.css_select("a[href^='/admin/ships/']")
    assert_not_empty links
    links.each { |link| assert_equal "false", link["data-turbo-prefetch"], link.to_html }
    amy.get "/admin/projects/#{@a.project_id}"
    amy.css_select("a[href^='/admin/ships/']").each { |link| assert_equal "false", link["data-turbo-prefetch"], link.to_html }
    amy.get "/admin/users/#{@a.user_id}"
    amy.css_select("a[href^='/admin/ships/']").each { |link| assert_equal "false", link["data-turbo-prefetch"], link.to_html }
  end

  # --- after a decision ---

  test "approving opens the next waiting ship nobody else has, and lets go of the decided one" do
    Ships::Claim.acquire(@b, @ben, now: NOW)
    amy = session_for(@amy)
    travel_to(NOW + 1.minute) do
      amy.get "/admin/ships/#{@a.id}"
      amy.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "" }
    end
    assert_equal "/admin/ships/#{@c.id}", URI(amy.response.location).path, "B is Ben's, so C is next"
    assert_equal "approved", @a.reload.status
    assert_nil @a.claimed_by_id
    assert_equal @amy.id, holder(@c)
    travel_to(NOW + 1.minute) { amy.follow_redirect! }
    assert_includes amy.response.body, "Approved. Credited"
  end

  test "approving from the queue goes through Ships::Approve and fires ship_approved.battletown once, with the ship id only" do
    events = []
    amy = session_for(@amy)
    ActiveSupport::Notifications.subscribed(->(*, payload) { events << payload }, "ship_approved.battletown") do
      travel_to(NOW) do
        amy.post "/admin/ships/next"
        assert_equal "/admin/ships/#{@a.id}", URI(amy.response.location).path
        amy.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "" }
        amy.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "" } # a second press pays and fires nothing
      end
    end
    assert_equal [ { ship_id: @a.id } ], events
    assert_equal "approved", @a.reload.status
    assert_equal 1, AdminAuditEvent.where(action: "ship_approved").count
  end

  test "rejecting opens the next waiting ship" do
    amy = session_for(@amy)
    travel_to(NOW) { amy.patch "/admin/ships/#{@a.id}/reject", params: { reason_note: "Needs a README" } }
    assert_equal "/admin/ships/#{@b.id}", URI(amy.response.location).path
    assert_equal "rejected", @a.reload.status
  end

  test "deciding a ship another admin has just decided is the usual no longer waiting, and pays once" do
    amy = session_for(@amy)
    ben = session_for(@ben)
    travel_to(NOW) { ben.post "/admin/ships/#{@a.id}/claim" }
    travel_to(NOW + 16.minutes) do
      amy.post "/admin/ships/#{@a.id}/claim" # Ben's claim lapsed: Amy has it
      amy.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "" }
      ben.patch "/admin/ships/#{@a.id}/approve", params: { approved_hours: "" } # Ben's stale page
      ben.follow_redirect!
    end
    assert_includes ben.response.body, "This ship is no longer waiting for review, so nothing was changed."
    assert_equal @amy.id, @a.reload.reviewer_id
    assert_equal 1, CoinTransaction.where(reference_type: "Ship", reference_id: @a.id, kind: "ship_approval").count
  end

  # --- skip and previous / next ---

  test "skip lets go of the ship and opens the next; skipped ships come back after Start again" do
    amy = session_for(@amy)
    travel_to(NOW) do
      amy.post "/admin/ships/next"
      amy.post "/admin/ships/#{@a.id}/skip"
    end
    assert_nil holder(@a)
    assert_equal "/admin/ships/#{@b.id}", URI(amy.response.location).path
    travel_to(NOW) do
      amy.post "/admin/ships/#{@b.id}/skip"
      amy.post "/admin/ships/#{@c.id}/skip"
    end
    assert_equal "/admin/ships", URI(amy.response.location).path
    travel_to(NOW) { amy.follow_redirect! }
    assert_includes amy.response.body, "3 skipped by you"
    assert_includes amy.response.body, "Start again (3 skipped)"
    travel_to(NOW) { amy.post "/admin/ships/next", params: { reset: "1" } }
    assert_equal "/admin/ships/#{@a.id}", URI(amy.response.location).path
  end

  test "a waiting ship shows the queue as cards: this one highlighted, the others linked, a picture on one someone else is on" do
    amy = session_for(@amy)
    ben = session_for(@ben)
    travel_to(NOW) { ben.post "/admin/ships/#{@c.id}/presence", as: :json }
    travel_to(NOW) { amy.get "/admin/ships/#{@b.id}" }
    page = Nokogiri::HTML(amy.response.body)
    assert_equal 1, page.css(".review-queue__card[aria-current=true][href='/admin/ships/#{@b.id}']").size
    assert_equal 1, page.css(".review-queue__card[href='/admin/ships/#{@a.id}'][data-turbo-prefetch=false][data-shortcut=k]").size
    assert_equal 1, page.css(".review-queue__card[href='/admin/ships/#{@c.id}'][data-shortcut=j] .review-queue__holder").size
    assert_empty page.css(".review-queue__card[href='/admin/ships/#{@a.id}'] .review-queue__holder")
    assert_empty page.css(".admin-queue")
  end

  test "a heartbeat never takes a ship someone else holds" do
    amy = session_for(@amy)
    ben = session_for(@ben)
    travel_to(NOW) { ben.post "/admin/ships/#{@a.id}/presence", as: :json }
    travel_to(NOW + 1.minute) { amy.post "/admin/ships/#{@a.id}/presence", as: :json }
    assert_equal @ben.id, holder(@a)
    assert_equal false, amy.response.parsed_body["held"]
    travel_to(NOW + 1.minute) { amy.post "/admin/ships/#{@a.id}/release" }
    assert_equal @ben.id, holder(@a), "releasing never drops somebody else's claim"
  end

  # --- counts ---

  test "the waiting counts on the queue, its rows and the dashboard are the same number, and live" do
    a_ship("Decided", days: 4, status: "approved")
    Ships::Claim.acquire(@b, @ben, now: Time.current)
    amy = session_for(@amy)
    amy.get "/admin/ships"
    body = amy.response.body
    rows = amy.css_select(".ship-card").size
    assert_equal 3, rows
    assert_includes body, "Waiting (3)"
    assert_includes body, "3 ships waiting."
    assert_includes body, "1 being reviewed right now."
    assert_includes body, "Ben Staff"
    amy.get "/admin"
    amy.assert_select ".admin-total", text: /3\s+waiting/
    amy.assert_select "a.admin-tile[href=?]", "/admin/ships", text: /3\s+Ships waiting/
    amy.assert_select "button", text: "Review next"
  end

  test "the queue actions write nothing personal to the request log" do
    io = StringIO.new
    old = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(io)
    begin
      amy = session_for(@amy)
      amy.post "/admin/ships/next"
      amy.post "/admin/ships/#{@a.id}/skip"
      ben = session_for(@ben)
      ben.get "/admin/ships/#{@b.id}"
      ben.post "/admin/ships/#{@b.id}/claim"
    ensure
      ActionController::Base.logger = old
    end
    assert_includes io.string, "admin/ships"
    [ "Amy Staff", "Ben Staff", "Teen of Ship" ].each { |name| assert_not_includes io.string, name }
  end
end
