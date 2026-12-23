require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# What the NEXT boss gets (PATCH /admin/bosses/settings): health and base rate. The live boss keeps what it spawned with.
class AdminBossSettingsTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  PATH = "/admin/bosses/settings".freeze

  def settings = BossSetting.current.reload

  def audit_rows = AdminAuditEvent.where(action: "boss_settings_updated").order(:id).to_a

  def change(hp:, rate:, version: settings.lock_version)
    patch PATH, params: { boss_setting: { next_hp: hp.to_s, next_hp_per_hour: rate.to_s, lock_version: version } }
  end

  test "signed-out visitors and non-admins get the plain 404 on every verb, and nothing is written" do
    before = settings.attributes
    requests = lambda do
      patch PATH, params: { boss_setting: { next_hp: "1", next_hp_per_hour: "1", lock_version: 0 } }
      assert_response :not_found
      put PATH, params: { boss_setting: { next_hp: "1", next_hp_per_hour: "1", lock_version: 0 } }
      assert_response :not_found
      get PATH
      assert_response :not_found
    end
    requests.call
    sign_in_as users(:onboarded)
    requests.call
    assert_equal before, settings.attributes
    assert_empty audit_rows
  end

  test "valid numbers are saved: the health as whole HP and the rate as a decimal stored in thousandths" do
    as_admin
    change(hp: 500, rate: "13.5")
    assert_redirected_to "/admin/bosses#next-boss"
    assert_match(/Saved\. The next boss will have 500 HP and take 13\.5 HP off for every hour shipped\. The live boss is not changed\./, flash[:notice])
    assert_equal [ 500, 13_500 ], [ settings.next_hp, settings.next_hp_per_hour_milli ]

    change(hp: 5000, rate: "10")
    assert_equal [ 5000, 10_000 ], [ settings.next_hp, settings.next_hp_per_hour_milli ]
    change(hp: 1, rate: "0.1")
    assert_equal [ 1, 100 ], [ settings.next_hp, settings.next_hp_per_hour_milli ]
    change(hp: 100_000, rate: "1000")
    assert_equal [ 100_000, 1_000_000 ], [ settings.next_hp, settings.next_hp_per_hour_milli ]
    change(hp: 7, rate: "0.333") # exact thousandths, no float rounding
    assert_equal 333, settings.next_hp_per_hour_milli
    put PATH, params: { boss_setting: { next_hp: "8", next_hp_per_hour: "2.5", lock_version: settings.lock_version } }
    assert_equal [ 8, 2500 ], [ settings.next_hp, settings.next_hp_per_hour_milli ]
  end

  test "zero, negative, absurd and non-numeric values are refused with a plain message and nothing is saved" do
    as_admin
    before = settings.attributes
    [
      [ 0, "10" ], [ -5, "10" ], [ 100_001, "10" ], [ 999_999_999_999, "10" ], [ "abc", "10" ], [ "12.5", "10" ], [ "", "10" ], [ "1e3", "10" ],
      [ 500, "0" ], [ 500, "0.099" ], [ 500, "-1" ], [ 500, "1000.001" ], [ 500, "99999" ], [ 500, "abc" ], [ 500, "1.2345" ], [ 500, "" ], [ 500, "1e3" ], [ 500, "NaN" ], [ 500, "10 HP" ]
    ].each do |hp, rate|
      change(hp: hp, rate: rate, version: settings.lock_version)
      assert_redirected_to "/admin/bosses#next-boss"
      assert_match(/Nothing was saved\./, flash[:alert], "#{hp.inspect} / #{rate.inspect}")
      assert_nil flash[:notice]
    end
    assert_equal before, settings.attributes
    assert_empty audit_rows

    change(hp: 0, rate: "abc")
    follow_redirect!
    assert_select "input[name='boss_setting[next_hp]'][value='0']"
    assert_select "input[name='boss_setting[next_hp_per_hour]'][value='abc']"
    change(hp: 0, rate: "abc")
    assert_match(/Health must be a whole number of HP from 1 to 100,000\./, flash[:alert])
    assert_match(/HP per hour must be a number from 0\.1 to 1000, with at most three decimals\./, flash[:alert])
  end

  test "saving does NOT change the live boss and DOES apply to the next spawn" do
    live = make_boss(hp: 500, hp_per_hour_milli: 10_000)
    as_admin
    change(hp: 2000, rate: "2")
    assert_equal [ 500, 10_000 ], [ live.reload.hp, live.hp_per_hour_milli ], "the live boss keeps its own health and rate"

    successor = Boss.transaction do
      Bosses::Chain.lock!
      Bosses::Spawn.after(live, at: Bosses::Chain.record_defeat(live, at: Time.utc(2026, 11, 20)))
    end
    assert_equal [ 2000, 2000 ], [ successor.hp, successor.hp_per_hour_milli ]
    assert_equal [ 500, 10_000 ], [ live.reload.hp, live.hp_per_hour_milli ], "and neither does the spawn"
  end

  test "the audit row carries the new numbers and the field names, and nothing is written when nothing changed" do
    as_admin
    change(hp: 750, rate: "5")
    row = audit_rows.sole
    assert_equal({ "changed" => "next_hp next_hp_per_hour_milli", "next_hp" => 750, "next_hp_per_hour_milli" => 5000 }, row.metadata)
    assert_equal [ "BossSetting", BossSetting::ID ], [ row.subject_type, row.subject_id ]
    assert_equal users(:onboarded).id, row.actor_id

    change(hp: 750, rate: "5")
    assert_equal "Nothing to change.", flash[:notice]
    assert_equal 1, audit_rows.size

    change(hp: 750, rate: "6")
    assert_equal "next_hp_per_hour_milli", audit_rows.last.metadata["changed"]
  end

  test "two admins saving at once: the second save is refused with a friendly message and the first stays" do
    as_admin
    stale = settings.lock_version
    change(hp: 600, rate: "10", version: stale)
    assert_redirected_to "/admin/bosses#next-boss"

    change(hp: 900, rate: "10", version: stale)
    assert_match(/Someone else changed these settings while you were editing/, flash[:alert])
    [ "", "99999999999999999999" ].each do |version|
      change(hp: 900, rate: "10", version: version)
      assert_match(/Someone else changed these settings/, flash[:alert])
    end
    assert_equal 600, settings.next_hp
    assert_equal 1, audit_rows.size
  end

  test "the settings form sits on the chain page with the current numbers and an honest estimate" do
    BossSetting.current.update!(next_hp: 500, next_hp_per_hour_milli: 10_000)
    as_admin
    get "/admin/bosses"
    assert_select "form[action=?][method=post] input[name=_method][value=patch]", PATH
    assert_select "input[name='boss_setting[next_hp]'][value='500'][required]"
    assert_select "input[name='boss_setting[next_hp_per_hour]'][value='10'][required]"
    assert_select "input[name='boss_setting[lock_version]'][value='0']", 1
    assert_select "#boss-rate-hint", text: /the next boss takes about 50 hours of shipped time before any activity bonus/
    assert_select "#boss-rate-hint", text: /Applies to the next boss only/
  end

  test "a request with no form is refused, never a 500" do
    as_admin
    patch PATH
    assert_response :bad_request
  end

  test "a NUL byte in any field is a redirect with a message, never a 500" do
    as_admin
    [ [ "5\u0000", "5" ], [ "\u00005", "5" ], [ "5", "1\u00002" ], [ "5\u0000 0", "5" ] ].each do |hp, rate|
      change(hp: hp, rate: rate)
      assert_response :redirect, [ hp, rate ].inspect
      assert flash[:alert] || flash[:notice], [ hp, rate ].inspect
    end
    patch PATH, params: { boss_setting: { next_hp: "5", next_hp_per_hour: "5", lock_version: "0\u0000" } }
    assert_response :redirect
  end
end
