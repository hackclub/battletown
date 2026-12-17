require "test_helper"
require_relative "../support/admin_sign_in"
require_relative "../support/r2_rows_helper"

# /admin/r2: image storage state, counts only. Staff only (the same 404 as an unknown path for everyone else), read-only, and never an object key,
# an id, the bucket, the account or the endpoint.
class AdminR2Test < ActionDispatch::IntegrationTest
  include AdminSignIn
  include R2RowsHelper

  test "signed-out visitors and non-admins get the same 404 as an unknown path" do
    get "/definitely-not-a-page"
    missing = response.body

    get "/admin/r2"
    assert_response :not_found
    assert_equal missing, response.body

    ENV["ADMIN_HCA_UIDS"] = "someone-else"
    sign_in_as users(:onboarded)
    get "/admin/r2"
    assert_response :not_found
    assert_equal missing, response.body
  end

  test "it is a read-only page: no form, no button, only a GET route, never cached" do
    as_admin
    get "/admin/r2"

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select ".admin-r2 form", 0
    assert_select ".admin-r2 button", 0
    assert_select ".admin-r2 input", 0
    post "/admin/r2"
    assert_response :not_found
    assert_equal [ "GET" ], Rails.application.routes.routes.select { |route| route.path.spec.to_s.start_with?("/admin/r2") }.map { |route| route.verb }
  end

  test "the dashboard links to it" do
    as_admin
    get "/admin"

    assert_select "a[href='#{admin_r2_path}']", text: "Image storage"
  end

  test "configured and the flag off: says new pictures still go to Postgres" do
    as_admin
    get "/admin/r2"

    assert_response :success
    assert_select "#r2-configured", text: "Yes"
    assert_select "#r2-flag", text: /Off/
    assert_select "#r2-write-mode", text: "Postgres"
    assert_select "#r2-banner", text: /New pictures still go to Postgres/
  end

  test "the flag on and not configured: R2 is not configured, uploads are refused, and the missing NAMES are listed" do
    ENV.delete("R2_BUCKET")
    ENV.delete("R2_SECRET_ACCESS_KEY")
    ImageStore.reset!
    as_admin

    with_feature(:r2_storage) { get "/admin/r2" }

    assert_response :success
    assert_select "#r2-banner.alert[data-variant=destructive]", text: /R2 is not configured/
    assert_select "#r2-banner", text: /uploads are being refused/
    assert_select "#r2-banner", text: /R2_BUCKET, R2_SECRET_ACCESS_KEY/
    assert_select "#r2-configured", text: "No"
    assert_select "#r2-write-mode", text: /uploads are refused/
  end

  test "the flag off and not configured: nothing uses R2" do
    ENV.delete("R2_BUCKET")
    ImageStore.reset!
    as_admin

    get "/admin/r2"

    assert_select "#r2-banner", text: /Nothing uses it/
  end

  test "the flag on for a group only is called partial, and on for everyone says so" do
    as_admin
    Flipper.enable_group(:r2_storage, :admins)
    get "/admin/r2"
    assert_select "#r2-flag", text: /On for some people/
    assert_select "#r2-banner", text: /on for some people only/

    Flipper.enable(:r2_storage)
    get "/admin/r2"
    assert_select "#r2-flag", text: /On for everyone/
    assert_select "#r2-write-mode", text: "R2"
  end

  test "rows per table: Postgres only, both, R2 only and the share moved" do
    Array.new(2) { |index| pg_row(ImageStore::Slots::BOSS, index + 1) }
    both_row(ImageStore::Slots::BOSS, 3)
    r2_row(ImageStore::Slots::BOSS, 4)
    as_admin

    get "/admin/r2"

    assert_select "#r2-tables-table tbody tr" do |rows|
      assert_equal 6, rows.size
      boss = rows.find { |row| row.text.include?("Boss pictures") }
      assert_equal %w[4 2 2 1 1 50%], boss.css("td").map { |cell| cell.text.strip }
    end
    assert_select "#r2-last-backfill", text: /never run/
  end

  test "pending deletions: the count, the oldest age, the stuck ones, and a warning when one is over a day old" do
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship), ImageStore::Keys.generate(:boss) ])
    R2Deletion.order(:id).first.update_columns(enqueued_at: 3.days.ago, attempts: 12)
    as_admin

    get "/admin/r2"

    assert_select "#r2-pending", text: "2"
    assert_select "#r2-stuck", text: "1"
    assert_select "#r2-oldest", text: /4320 minutes/
    assert_select "#r2-deletions-warning", text: /more than a day/
    assert_select "#r2-last-drain", text: /never run/
  end

  test "no warning while deletions are fresh, and none at all when there are none" do
    as_admin
    get "/admin/r2"
    assert_select "#r2-oldest", text: "none"
    assert_select "#r2-deletions-warning", 0

    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])
    get "/admin/r2"
    assert_select "#r2-deletions-warning", 0
  end

  test "the last backfill, verify, drain and sweep runs are shown with their counts, a dry run called a dry run" do
    JobRun.create!(name: "r2:backfill", started_at: 3.hours.ago, finished_at: 3.hours.ago, status: "ok", counts: { "moved" => 7, "remaining" => 2, "applied" => 1 })
    JobRun.create!(name: "r2:verify", started_at: 2.hours.ago, finished_at: 2.hours.ago, status: "ok", counts: { "checked" => 9, "ok" => 9 })
    JobRun.create!(name: "r2:drain", started_at: 4.minutes.ago, finished_at: 4.minutes.ago, status: "ok", counts: { "done" => 3, "failed" => 1 })
    JobRun.create!(name: "r2:sweep", started_at: 1.hour.ago, finished_at: 1.hour.ago, status: "ok", counts: { "listed" => 40, "orphans" => 30, "braked" => 1, "applied" => 0 })
    as_admin

    get "/admin/r2"

    assert_select "#r2-last-backfill", text: /applied/
    assert_select "#r2-last-backfill", text: /moved 7/
    assert_select "#r2-last-verify", text: /checked 9/
    assert_select "#r2-last-verify", text: /ok 9/
    assert_select "#r2-last-drain", text: /done 3, failed 1/
    assert_select "#r2-last-sweep", text: /dry run/
    assert_select "#r2-last-sweep", text: /listed 40/
    assert_select "#r2-last-sweep", text: /stopped by the safety brake/
  end

  test "it holds no object key, id, bucket, account, endpoint or credential, however many rows there are" do
    r2_row(ImageStore::Slots::BOSS, 1)
    r2_row(ImageStore::Slots::SHOP, 2)
    r2_row(ImageStore::Slots::AVATAR, 3)
    ImageStore::Deletions.enqueue([ ImageStore::Keys.generate(:ship) ])
    keys = [ BossImage, ShopItem, SlackProfile ].flat_map { |model| model.where.not(ImageStore::Slots.for_model(model).key => nil).pluck(ImageStore::Slots.for_model(model).key) } + R2Deletion.pluck(:object_key)
    as_admin

    with_feature(:r2_storage) { get "/admin/r2" }

    assert_response :success
    [ R2StubHelper::SECRET, R2StubHelper::KEY_ID, R2StubHelper::BUCKET, "127.0.0.1", @r2.port.to_s, "images/", "r2.cloudflarestorage.com", *keys ].each do |secret|
      assert_not_includes response.body, secret
    end
    assert_no_match(%r{/admin/users/\d+}, response.body)
    assert_equal 0, @r2.request_count, "the page never asks R2 for anything"
  end

  test "strict CSP: no inline script, style or handler on the page" do
    as_admin
    get "/admin/r2"

    assert_select ".admin-r2 script", 0
    assert_select ".admin-r2 [style]", 0
    assert_select ".admin-r2 [onclick], .admin-r2 [onload]", 0
    assert_select "script:not([src]):not([nonce])", 0
  end

  test "it works with no job runs and an empty database of pictures" do
    BossImage.delete_all
    as_admin

    get "/admin/r2"

    assert_response :success
    assert_select "#r2-last-sweep", text: /never run/
  end
end
