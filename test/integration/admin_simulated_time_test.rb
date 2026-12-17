require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/bosses_helper"
require_relative "../support/shop_helper"

# The staff "Simulate time" panel (Admin::SimulatedTimesController) as a browser drives it: who may reach it, the gear menu item and pop-up on the
# dashboard, the chip, the frame answers, CSRF, the throttle prefix, the logs and what the dashboard costs.
class AdminSimulatedTimeTest < ActionDispatch::IntegrationTest
  include AdminSignIn
  include BossesHelper
  include ShopTestHelper

  NOW = Time.utc(2026, 12, 3, 18)
  TODAY = Date.new(2026, 12, 3) # in Los Angeles, at 10:00

  setup do
    travel_to NOW
    @staff = users(:onboarded)
    @staff.update_columns(time_zone: "America/Los_Angeles", created_at: Time.utc(2026, 11, 1, 20), signed_up_on: Date.new(2026, 11, 1))
    @player = users(:new_user)
    @player.update_columns(onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 6, prize_key: "tshirt", project_kind: "game", coding_days: 5,
                           coding_time: "18:30", created_at: Time.utc(2026, 11, 1), signed_up_on: Date.new(2026, 11, 1), time_zone: "UTC")
    make_boss
  end

  def frame_headers = { "Turbo-Frame" => "simulated_time" }

  def token = AdminUsers::Adjustment.new_token

  def add_params(**extra) = { minutes: "15", date: TODAY.iso8601, target: "project", token: token }.merge(extra)

  def routes
    [ [ :get, admin_simulated_time_path, {} ], [ :post, admin_simulated_time_path, add_params ], [ :post, fill_admin_simulated_time_path, { days: "7", token: token } ],
      [ :delete, admin_simulated_time_path, { token: token } ] ]
  end

  # --- who may reach it ---

  test "every route is the plain 404 for a signed-out visitor and for a player, and writes nothing" do
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    [ nil, @player, @staff ].each do |visitor|
      sign_in_as(visitor) if visitor
      routes.each do |verb, path, params|
        process(verb, path, params: params)
        assert_response :not_found, "#{verb} #{path} as #{visitor&.hca_uid || 'nobody'}"
      end
    end
    assert_equal [ 0, 0 ], [ HourEntry.count, AdminAuditEvent.count ]
  end

  test "a player's dashboard has no Staff item, no pop-up and no link to the panel anywhere in its HTML" do
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    HourEntry.create!(user: @player, local_date: TODAY, seconds: 900, source: "adjustment", note: AdminUsers::SimulatedHours::REASON,
                      created_by: StaffSimulation.created_by_for(@player), idempotency_key: "staff_sim:#{'a' * 32}")
    sign_in_as @player
    get dashboard_path
    assert_response :success
    assert_not_includes response.body, "/admin/users/simulated-time"
    assert_not_includes response.body, "Staff: add time"
    assert_not_includes response.body, 'data-turbo-frame="simulated_time"'
    assert_not_includes response.body, 'id="simulated_time"'
    assert_not_includes response.body, "simtime-chip\""
    assert_not_includes response.body, "Simulated time on your account"
    assert_select "dialog#simulated-time-dialog", 0
  end

  test "a staff dashboard has the gear menu item and the pop-up, empty until it opens; the chip shows only while simulated time is on" do
    as_admin(@staff)
    get dashboard_path
    assert_response :success
    assert_select ".account-menu__items a.account-menu__item--staff[role=menuitem][data-turbo-frame=simulated_time][href='#{admin_simulated_time_path}']", text: "Staff: add time"
    assert_select "dialog#simulated-time-dialog[data-controller=modal][data-modal-frame-value=simulated_time][data-modal-return-focus-value=summary]", 1
    assert_select "dialog#simulated-time-dialog turbo-frame#simulated_time[src]", 0, "nothing is fetched until it opens"
    assert_select "dialog#simulated-time-dialog [style], dialog#simulated-time-dialog script, dialog#simulated-time-dialog [onclick]", 0
    assert_select ".simtime-chip", 0

    post admin_simulated_time_path, params: add_params(minutes: "30")
    get dashboard_path
    assert_select "p.simtime-chip.admin-only[role=status]", text: /Simulated time on your account:\s*30 min/
    assert_select ".simtime-chip a[data-turbo-frame=simulated_time][href='#{admin_simulated_time_path}']", text: "Change or remove"
  end

  test "the admin person page offers the shortcut on your own page only" do
    as_admin(@staff)
    get admin_user_path(@staff)
    assert_select "a.btn[href='#{admin_simulated_time_path}']", text: "Add time to my account"
    get admin_user_path(@player)
    assert_select "a[href='#{admin_simulated_time_path}']", 0
  end

  # --- the panel, in the pop-up and as a page ---

  test "in the pop-up the panel answers into its frame: add, fill to a 7-day streak, reset, each marking the page behind as changed" do
    as_admin(@staff)
    get admin_simulated_time_path, headers: frame_headers
    assert_response :success
    assert_select ".account-menu", 0, "a frame answer is the panel only, no page around it"
    assert_select "turbo-frame#simulated_time", 1
    assert_select "turbo-frame#simulated_time [data-modal-target=changed]", 0
    assert_select "input[type=date][name=date][value='#{TODAY.iso8601}'][min='2026-11-19'][max='#{TODAY.iso8601}']"
    assert_select "button[name=minutes]", count: 5 # 15, 30, 60, 120 and the custom one
    assert_select "input[type=hidden][name=token]", 3
    assert_select "turbo-frame#simulated_time [style], turbo-frame#simulated_time script", 0

    post admin_simulated_time_path, params: add_params, headers: frame_headers
    assert_equal 303, response.status
    assert_equal "/admin/users/simulated-time?days=1&done=add-applied&minutes=15&on=2026-12-03", URI(response.location).request_uri
    follow_redirect!(headers: frame_headers)
    assert_select "turbo-frame#simulated_time .settings-saved", text: /Added 15 simulated minutes on 2026-12-03/
    assert_select "turbo-frame#simulated_time [data-modal-target=changed]", 1
    assert_select ".simtime-frame__now", text: /15 min/

    post fill_admin_simulated_time_path, params: { days: "7", target: "project", token: token }, headers: frame_headers
    follow_redirect!(headers: frame_headers)
    assert_select ".settings-saved", text: /Topped up 6 days/
    assert_equal 7, Dashboard::Streaks.call(user: @staff.reload, today: TODAY).quick_days

    delete admin_simulated_time_path, params: { token: token }, headers: frame_headers
    follow_redirect!(headers: frame_headers)
    assert_select ".settings-saved", text: /Removed 105 simulated minutes/
    assert_select ".simtime-frame__now", text: /No simulated time on your account/
    assert_equal 0, StaffSimulation.net_seconds(@staff)
    assert_equal %w[time_simulated time_simulated simulated_time_removed], AdminAuditEvent.order(:id).pluck(:action)
  end

  test "the result in the address is only ever a fixed sentence: unknown codes and odd numbers are ignored" do
    as_admin(@staff)
    get admin_simulated_time_path(done: "<script>alert(1)</script>", minutes: "15"), headers: frame_headers
    assert_select ".settings-saved", 0
    assert_select "[data-modal-target=changed]", 0
    get admin_simulated_time_path(done: "reset-applied", minutes: "lots"), headers: frame_headers
    assert_select ".settings-saved", text: /Removed the made-up staff-simulation link/
    get admin_simulated_time_path(done: "fill-nothing"), headers: frame_headers
    assert_select "[data-modal-target=changed]", 0, "nothing changed, so the page behind is not refreshed"
  end

  test "a preset button sends its minutes and the custom one sends the typed number" do
    as_admin(@staff)
    post admin_simulated_time_path, params: add_params(minutes: "120")
    post admin_simulated_time_path, params: add_params(minutes: "custom", custom_minutes: "7")
    assert_equal [ 7200, 420 ], StaffSimulation.entries(@staff).order(:id).pluck(:seconds)
  end

  test "a refused add shows why inside the frame and writes nothing" do
    as_admin(@staff)
    post admin_simulated_time_path, params: add_params(minutes: "custom", custom_minutes: "9999"), headers: frame_headers
    assert_response :unprocessable_content
    assert_select "turbo-frame#simulated_time .error-summary", text: /Minutes must be a whole number from 1 to 720/
    post admin_simulated_time_path, params: add_params(date: (TODAY - 20).iso8601), headers: frame_headers
    assert_select ".error-summary", text: /Date must be from 2026-11-19 to 2026-12-03/
    assert_equal [ 0, 0 ], [ HourEntry.count, AdminAuditEvent.count ]
  end

  test "opened as a page it sits in the staff frame, and a double submit of one form writes once" do
    as_admin(@staff)
    get admin_simulated_time_path
    assert_select "h1", text: "Simulate time on your account"
    assert_select ".admin-only turbo-frame#simulated_time", 1
    form = add_params
    post admin_simulated_time_path, params: form
    post admin_simulated_time_path, params: form
    follow_redirect!
    assert_equal 1, StaffSimulation.entries(@staff).count
    assert_equal 1, AdminAuditEvent.count
    assert_select ".settings-saved", text: /That was already added, so nothing changed/
    assert_empty flash.to_h, "the result travels in the address, never the flash (the dashboard behind would show it as a toast)"
  end

  # --- the ship page ---

  test "sending a ship for review with simulated time on the account is refused on the ship page with the reason, and nothing hits the boss" do
    verified!(@staff)
    as_admin(@staff)
    project = Project.create!(user: @staff, name: "Real One", kind: "game", active: true)
    project.hackatime_links.create!(user_id: @staff.id, hackatime_project: "real-one", link_method: "manual")
    HourEntry.create!(user: @staff, local_date: TODAY - 1, seconds: 2 * 3600, source: "manual", note: "real", hackatime_project: "real-one", idempotency_key: "real-ship")
    post admin_simulated_time_path, params: add_params(minutes: "60")

    post project_ships_path(project), params: { project: { repo_url: "https://github.com/octo/real-one", based_on_tutorial: "false" }, ship: { description: "Built it" }, ship_action: "submit" }
    assert_response :unprocessable_content
    assert_select ".toast[data-category='error']", text: /simulated staff time on your account.*would hurt the live boss/m
    assert_equal 0, Ship.where(project_id: project.id, status: %w[submitted approved]).count
    assert_equal 0, Bosses::Damage.for(Boss.live.first)
  end

  # --- the audit trail ---

  test "a system removal reads as System on /admin/audit and on the person's page; a deleted staff member still reads as a former one" do
    as_admin(@staff)
    post admin_simulated_time_path, params: add_params(minutes: "30")
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    StaffSimulation.remove_all!(@player.reload, trigger: "rake") # nothing to take out: no row
    StaffSimulation.remove_all!(@staff.reload, trigger: "rake")
    AdminAuditEvent.create!(actor: nil, action: "hours_adjusted", subject_type: "User", subject_id: @staff.id, metadata: { seconds: 60 }, created_at: Time.current)
    ENV["ADMIN_HCA_UIDS"] = [ @staff.hca_uid, @player.hca_uid ].join(",")

    sign_in_as @player
    [ admin_audit_path, admin_user_path(@staff) ].each do |path|
      get path
      assert_response :success
      removed = css_select("tr").find { |row| row.text.include?("Simulated time removed") }
      assert removed, "#{path} lists the removal"
      assert_includes removed.text, "System", path
      assert_not_includes removed.text, "Former staff member", path
      adjusted = css_select("tr").find { |row| row.text.include?("Hours adjusted") }
      assert_includes adjusted.text, "Former staff member", path
    end
  end

  # --- CSRF, the throttle, the logs ---

  test "every write needs a CSRF token from staff, and a player without one still gets the 404" do
    as_admin(@staff)
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    begin
      routes.reject { |verb, *| verb == :get }.each do |verb, path, params|
        process(verb, path, params: params)
        assert_response :unprocessable_content, "#{verb} #{path}"
      end
      ENV["ADMIN_HCA_UIDS"] = "someone-else"
      routes.reject { |verb, *| verb == :get }.each do |verb, path, params|
        process(verb, path, params: params)
        assert_response :not_found, "#{verb} #{path}"
      end
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
    assert_equal [ 0, 0 ], [ HourEntry.count, AdminAuditEvent.count ]
  end

  test "the writes sit under /admin/users, so the staff user-management write throttle covers them" do
    rule = Rack::Attack.throttles.fetch("admin_users_write/ip")
    routes.reject { |verb, *| verb == :get }.each do |verb, path, _|
      request = Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: verb.to_s.upcase, "REMOTE_ADDR" => "203.0.113.77"))
      assert_equal "203.0.113.77", rule.block.call(request), "#{verb} #{path}"
    end
  end

  test "tokens stay out of the request log" do
    as_admin(@staff)
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActionController::Base.logger = ActiveSupport::Logger.new(io)
    secret = "b" * 32
    post admin_simulated_time_path, params: add_params(token: secret)
    assert_not_includes io.string, secret
    assert_includes io.string, "[FILTERED]"
  ensure
    Rails.logger = ActionController::Base.logger = original
  end

  # --- what the dashboard costs ---

  test "the dashboard costs a player nothing more, and staff one statement (the chip's sum)" do
    counts = lambda do
      get dashboard_path
      count = 0
      counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get dashboard_path }
      assert_response :success
      count
    end
    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as @staff
    player_count = counts.call
    ENV["ADMIN_HCA_UIDS"] = @staff.hca_uid
    staff_count = counts.call
    assert_operator player_count, :<=, 31 # 30 and the held-coins query (Coins::Hold.summary)
    assert_operator staff_count - player_count, :<=, 1, "player #{player_count}, staff #{staff_count}"
    assert_not_includes response.body, "Simulated time on your account"
  end
end
