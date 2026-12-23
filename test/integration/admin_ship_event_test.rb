require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/ship_events_helper"

# /admin/ship_event: staff write the event, read the counts and give the sticker by hand. Staff only, and it works with the flag off.
class AdminShipEventTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include ShipEventsHelper

  setup do
    @admin = users(:onboarded)
    @teen = users(:new_user)
    ensure_event_prize!
  end

  def valid_params(**overrides)
    { name: "Ship week", starts_at: "2026-12-20T07:00", ends_at: "2026-12-27T07:00", goal_hours: "5", prize_key: "event_sticker" }.merge(overrides)
  end

  test "signed out and a teen get the same 404 as a path that does not exist, on every route" do
    [ [ :get, admin_ship_event_path ], [ :post, admin_ship_event_path ], [ :patch, admin_ship_event_path ], [ :post, grants_admin_ship_event_path ] ].each do |verb, path|
      public_send(verb, path)
      assert_response :not_found, "signed out #{verb} #{path}"
    end
    sign_in_as @teen
    [ [ :get, admin_ship_event_path ], [ :post, admin_ship_event_path, { ship_event: valid_params.merge(key: "x") } ], [ :post, grants_admin_ship_event_path, { event_key: "x", person: "a" } ] ].each do |verb, path, params|
      public_send(verb, path, params: params)
      assert_response :not_found, "teen #{verb} #{path}"
    end
    assert_equal 0, ShipEvent.count
    assert_equal 0, AdminAuditEvent.where(action: %w[ship_event_saved ship_event_granted]).count
  end

  test "staff see the page with no event yet, with the flag off, and the nav links to it" do
    as_admin(@admin)
    get admin_ship_event_path
    assert_response :success
    assert_select "h1", "Ship event"
    assert_select "code", text: "ship_event"
    assert_match(/Flag \(ship_event\): off/, response.body)
    assert_select "form[action='#{admin_ship_event_path}'] button", text: "Start the event"
    assert_select "a[href='#{admin_ship_event_path}']", minimum: 1
  end

  test "staff start an event: times typed in Eastern are saved as instants, with the goal in seconds, and audited" do
    as_admin(@admin)
    assert_difference [ "ShipEvent.count", "AdminAuditEvent.where(action: 'ship_event_saved').count" ], 1 do
      post admin_ship_event_path, params: { ship_event: valid_params(key: "ship_week_1", goal_hours: "2.5") }
    end
    assert_redirected_to admin_ship_event_path
    event = ShipEvent.find_by!(key: "ship_week_1")
    assert_equal EVENT_START, event.starts_at
    assert_equal EVENT_END, event.ends_at
    assert_equal 9000, event.goal_seconds
    assert_equal "event_sticker", event.prize_key
    follow_redirect!
    assert_select "#event-window", text: /Sun 20 Dec 2026, 7:00 AM EST \(12:00 UTC\) to Sun 27 Dec 2026, 7:00 AM EST \(12:00 UTC\)/
    assert_select "label", text: "Starts (Eastern Time)"
    assert_select "label", text: "Ends (Eastern Time)"
    assert_select "input#event-starts[value=?]", "2026-12-20T07:00"
  end

  test "Eastern times follow the daylight saving change: the same wall clock is a different instant in March" do
    as_admin(@admin)
    post admin_ship_event_path, params: { ship_event: valid_params(key: "dst", starts_at: "2027-03-12T12:00", ends_at: "2027-03-16T12:00") }
    event = ShipEvent.find_by!(key: "dst")
    assert_equal Time.utc(2027, 3, 12, 17), event.starts_at # EST, UTC-5
    assert_equal Time.utc(2027, 3, 16, 16), event.ends_at   # EDT, UTC-4 (the clocks moved on 14 March)
    follow_redirect!
    assert_select "#event-window", text: /Fri 12 Mar 2027, 12:00 PM EST \(17:00 UTC\) to Tue 16 Mar 2027, 12:00 PM EDT \(16:00 UTC\)/
    assert_select "input#event-ends[value=?]", "2027-03-16T12:00"
  end

  test "the new-event form starts at the next Eastern hour and runs a week of calendar days" do
    travel_to Time.utc(2027, 3, 10, 15, 30) do # 10:30 EST; a week on is 17 March, in EDT
      as_admin(@admin)
      get admin_ship_event_path
    end
    assert_select "input#new-event-starts[value=?]", "2027-03-10T11:00"
    assert_select "input#new-event-ends[value=?]", "2027-03-17T11:00"
  end

  test "the new-event form starts where the running event ends, so saving it as it stands does not overlap" do
    as_admin(@admin)
    make_event
    travel_to EVENT_START + 1.day do
      get admin_ship_event_path
    end
    assert_select "input#new-event-starts[value=?]", "2026-12-27T07:00"
    assert_select "input#new-event-ends[value=?]", "2027-01-03T07:00"
  end

  test "bad input is shown back with the reasons and saves nothing: overlap, a paid prize, a goal that is not a number" do
    as_admin(@admin)
    make_event
    post admin_ship_event_path, params: { ship_event: valid_params(key: "second", starts_at: "2026-12-26T12:00", ends_at: "2026-12-30T12:00") }
    assert_response :unprocessable_content
    assert_select ".admin-form__errors", text: /Only one event can run at a time/
    post admin_ship_event_path, params: { ship_event: valid_params(key: "third", starts_at: "2027-01-01T00:00", ends_at: "2027-01-02T00:00", prize_key: "tshirt") }
    assert_response :unprocessable_content
    assert_select ".admin-form__errors", text: /event prize/
    post admin_ship_event_path, params: { ship_event: valid_params(key: "third", starts_at: "2027-01-01T00:00", ends_at: "2027-01-02T00:00", goal_hours: "lots") }
    assert_response :unprocessable_content
    assert_equal 1, ShipEvent.count
  end

  test "staff edit the event: the window, the goal and the name, but never the key" do
    as_admin(@admin)
    event = make_event
    patch admin_ship_event_path, params: { ship_event: valid_params(key: event.key, name: "Ship fortnight", ends_at: "2027-01-03T12:00", goal_hours: "10") }
    assert_redirected_to admin_ship_event_path
    event.reload
    assert_equal "Ship fortnight", event.name
    assert_equal Time.utc(2027, 1, 3, 17), event.ends_at # 12:00 Eastern (EST)
    assert_equal 36_000, event.goal_seconds
    assert_equal "ship_week_1", event.key
    patch admin_ship_event_path, params: { ship_event: valid_params(key: "nope") }
    assert_response :not_found
  end

  test "an edit that fails is shown back on the edit form" do
    as_admin(@admin)
    event = make_event
    patch admin_ship_event_path, params: { ship_event: valid_params(key: event.key, ends_at: "2026-12-19T12:00") }
    assert_response :unprocessable_content
    assert_select ".admin-form__errors", text: /The end has to be after the start/
    assert_equal EVENT_END, event.reload.ends_at
  end

  test "the counts and the lists link people to their admin page" do
    event = make_event
    earned, claimed = users(:onboarded), users(:new_user)
    trimmed, open = 2.times.map { |i| User.create!(hca_uid: "ident!event-#{i}-#{SecureRandom.hex(3)}", email: "event#{i}-#{SecureRandom.hex(3)}@example.test", display_name: "Event Player #{i}") }
    as_admin(earned)
    make_event_ship(earned, status: "submitted", coded: 5 * 3600)
    make_event_ship(claimed, status: "submitted", coded: 5 * 3600)
    make_claim(claimed, event)
    make_event_ship(trimmed, status: "approved", coded: 5 * 3600, approved: 3600)
    make_event_ship(open, status: "submitted", coded: 3600)
    make_event_ship(open, status: "withdrawn", coded: 5 * 3600)
    get admin_ship_event_path
    assert_response :success
    counts = css_select("#event-counts dd").map { |node| node.text.strip }
    assert_equal %w[4 2 1], counts
    assert_select "#earned-list a[href='#{admin_user_path(earned)}']", 1
    assert_select "#claimed-list a[href='#{admin_user_path(claimed)}']", 1
  end

  test "staff give the sticker by hand: audited, then the person is earned" do
    as_admin(@admin)
    event = make_event
    assert_difference [ "ShipEventGrant.count", "AdminAuditEvent.where(action: 'ship_event_granted').count" ], 1 do
      post grants_admin_ship_event_path, params: { event_key: event.key, person: @teen.email, note: "Sent back, shipped again after the end" }
    end
    assert_redirected_to admin_ship_event_path
    follow_redirect!
    assert_select ".toast, .alert, [role=status]", text: /Granted/
    assert_equal @admin, ShipEventGrant.last.granted_by
    Flipper.enable(:ship_event)
    assert_equal :earned, ShipEvents::Progress.for(@teen, now: EVENT_START + 2.days).state
    assert_select "#event-counts dd", text: "1", count: 1 # the granted person is the one earned
  end

  test "granting to nobody, or twice, is refused with a message" do
    as_admin(@admin)
    event = make_event
    post grants_admin_ship_event_path, params: { event_key: event.key, person: "nobody@example.test" }
    assert_redirected_to admin_ship_event_path
    assert_match(/No Battletown account/, flash[:alert])
    2.times { post grants_admin_ship_event_path, params: { event_key: event.key, person: @teen.id.to_s } }
    assert_match(/already has the sticker/, flash[:alert])
    assert_equal 1, ShipEventGrant.count
  end

  test "the audit page lists the new actions" do
    as_admin(@admin)
    post admin_ship_event_path, params: { ship_event: valid_params(key: "ship_week_1") }
    get admin_audit_path
    assert_response :success
    assert_match(/Ship event saved/, response.body)
  end
end
