require "test_helper"
require_relative "../../support/notifications_helper"
require_relative "../../support/dms_helper"

# The services behind /admin/messages: statistics (Wilson), the preview, the variables and the test sender.
class Dms::AdminPagesServicesTest < ActiveSupport::TestCase
  include NotificationsHelper
  include DmsHelper

  setup do
    @message = create_dm(variants: [ { label: "a", body: "Hi {name}" }, { label: "b", body: "Yo {name}", buttons: [ ACTION_BUTTON ] } ], holdout_percent: 10)
    @a, @b = @message.variants.to_a
    @user = create_user(display_name: "Sam Rivera")
  end

  def make_send(variant:, status: "sent", holdout: false, test: false, clicked: false, converted: false, opted_out: false)
    DmSend.create!(user: create_user, dm_message: @message, dm_variant: variant, subject_key: SecureRandom.hex(4), status: status, holdout: holdout, test: test,
                   sent_at: (Time.current if status == "sent"), clicked_at: (Time.current if clicked), converted_at: (Time.current if converted), opted_out_at: (Time.current if opted_out))
  end

  # --- Wilson ---

  test "the Wilson interval matches known values and stays inside 0 and 1" do
    low, high = Dms::Stats.wilson(10, 100)
    assert_in_delta 0.0552, low, 0.0005
    assert_in_delta 0.1744, high, 0.0005
    assert_nil Dms::Stats.wilson(0, 0)
    assert_in_delta 0.0, Dms::Stats.wilson(0, 20).first, 1e-9
    assert_in_delta 1.0, Dms::Stats.wilson(20, 20).last, 1e-9
    assert_operator Dms::Stats.wilson(1, 2).first, :>=, 0
  end

  # --- stats ---

  test "rows count assigned, sent, clicked, converted and opted out per variant and for the holdout, and never count test sends" do
    2.times { make_send(variant: @a, clicked: true, converted: true) }
    make_send(variant: @a)
    make_send(variant: @b, status: "queued")
    make_send(variant: @b, opted_out: true)
    make_send(variant: nil, status: "held_out", holdout: true, converted: true)
    make_send(variant: @a, test: true, clicked: true, converted: true)

    a, b, holdout = Dms::Stats.for_message(@message)
    assert_equal [ 3, 3, 2, 2, 0 ], [ a.assigned, a.sent, a.clicked, a.converted, a.opted_out ]
    assert_in_delta 2 / 3.0, a.click_rate, 1e-9
    assert_equal [ 2, 1, 0, 0, 1 ], [ b.assigned, b.sent, b.clicked, b.converted, b.opted_out ]
    assert_equal [ true, 1, 1 ], [ holdout.holdout, holdout.assigned, holdout.converted ]
    assert_in_delta 1.0, holdout.conversion_rate, 1e-9
  end

  test "a new test starts the numbers from zero and all time still shows the old sends" do
    make_send(variant: @a)
    @message.update!(test_started_at: 1.minute.from_now)
    assert_equal 0, Dms::Stats.for_message(@message).first.assigned
    assert_equal 1, Dms::Stats.for_message(@message, all_time: true).first.assigned
  end

  test "summaries give the index its numbers without counting tests or the holdout" do
    make_send(variant: @a, clicked: true, converted: true)
    make_send(variant: @a)
    make_send(variant: nil, status: "held_out", holdout: true)
    make_send(variant: @a, test: true)
    summary = Dms::Stats.summaries([ @message ]).fetch(@message.id)
    assert_equal [ 2, 2, 1, 1, 2 ], [ summary.assigned, summary.sent, summary.clicked, summary.converted, summary.sent_7d ]
    assert_not_nil summary.last_sent_at
  end

  # --- preview ---

  test "a preview fills the variables and says which one is missing or unknown" do
    ok = Dms::Preview.render(body: "Hi {name}", buttons: [], values: { "name" => "Sam" }, known: %w[name])
    assert ok.renderable?
    assert_equal "Hi Sam", ok.text

    missing = Dms::Preview.render(body: "Hi {name}, your {prize}", buttons: [], values: { "name" => "Sam" }, known: %w[name prize])
    assert_not missing.renderable?
    assert_equal %w[prize], missing.missing
    assert_match(/\{prize\} has no value/, missing.problems.first)

    unknown = Dms::Preview.render(body: "Hi {nme}", buttons: [], values: { "name" => "Sam" }, known: %w[name])
    assert_equal %w[nme], unknown.unknown
    assert_match(/not a variable/, unknown.problems.first)
  end

  test "a preview of a button link fills its address and a variable in a button counts as used" do
    preview = Dms::Preview.render(body: "Hi", buttons: [ { "label" => "Go", "kind" => "link", "url_template" => "{dashboard_url}" } ], values: {}, known: %w[dashboard_url])
    assert_equal %w[dashboard_url], preview.missing
  end

  test "Slack text becomes safe HTML" do
    html = Dms::SlackMarkup.to_html("*bold* <script>x</script> &amp; <https://a.test/x|link>")
    assert_includes html, "<strong>bold</strong>"
    assert_includes html, "&lt;script&gt;"
    assert_includes html, '<a href="https://a.test/x"'
    assert_not_includes html, "<script>"
  end

  test "variables come from the player when they can and from samples otherwise" do
    @user.update!(prize_key: nil)
    values = Dms::Variables.values("intro", @user)
    assert_empty values.values, "a player with no prize has no {prize}"
    assert_equal "Mechanical keyboard", Dms::Variables.values("intro").values["prize"]
    assert_equal "Sam", Dms::Variables.values("cheer", @user).values["name"]
  end

  # --- test sender ---

  test "a test goes to the admin's own Slack id, leaves a test send, and works while the message is off and the person is an admin" do
    @message.update!(enabled: false)
    admin = create_user(display_name: "Admin")
    adapter = FakeAdapter.new
    result = Dms::TestSender.call(admin: admin, variant: @a, vars: { "name" => "Sam" }, adapter: adapter)
    assert result.ok?, result.message
    assert_equal [ admin.slack_id ], adapter.calls.map { |call| call[:slack_id] }
    assert_equal "Hi Sam", adapter.calls.first[:text]
    send = DmSend.find_by!(user: admin, test: true)
    assert_equal "sent", send.status
    assert_empty DmSend.counted.where(user: admin)
  end

  test "a test is refused with no Slack id, with an unfillable wording and when the adapter does not deliver" do
    no_slack = create_user(slack_id: nil)
    adapter = FakeAdapter.new
    assert_not Dms::TestSender.call(admin: no_slack, variant: @a, vars: { "name" => "Sam" }, adapter: adapter).ok?
    assert_not Dms::TestSender.call(admin: @user, variant: @a, vars: {}, adapter: adapter).ok?
    assert_empty adapter.calls

    log = FakeAdapter.new(delivers: false)
    result = Dms::TestSender.call(admin: @user, variant: @a, vars: { "name" => "Sam" }, adapter: log)
    assert_not result.ok?
    assert_equal "skipped", DmSend.where(user: @user, test: true).last.status
  end
end
