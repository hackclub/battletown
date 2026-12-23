require "test_helper"
require_relative "../../support/slack_profiles_helper"

# Slack profile pictures with the R2 option: the refresh job puts the picture before saving the row, a failed put keeps the current picture and
# retries later, and replacing or wiping a picture queues the old object for deletion.
class SlackProfiles::RefreshR2Test < ActiveSupport::TestCase
  include SlackProfilesHelper
  include R2StubHelper

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    r2_fast_timeouts
  end

  teardown { Rails.cache = @original_cache }

  def refresh(user, router = slack_router, now: Time.current)
    outcome = nil
    with_bot_token { with_network(router) { outcome = SlackProfiles::Refresh.call(user, now: now) } }
    outcome
  end

  def profile_for(user) = SlackProfile.find_by!(user_id: user.id)

  def pending_keys = R2Deletion.pending.pluck(:object_key)

  def red = slack_router(picture: StreamResponse.new(200, picture_bytes(:png, color: [ 220, 60, 90 ]), "content-type" => "image/png"))

  def blue = slack_router(picture: StreamResponse.new(200, picture_bytes(:png, color: [ 20, 60, 220 ]), "content-type" => "image/png"))

  test "flag off with R2 configured: the picture goes in the row and R2 sees no request" do
    user = slack_player
    refresh(user)

    profile = profile_for(user)
    assert_not_nil profile.picture
    assert_nil profile.picture_storage_key
    assert_equal 0, @r2.request_count
  end

  test "flag on: the picture is put to R2 and the row keeps the key, size and hash" do
    user = slack_player
    outcome = r2_flag_on { refresh(user) }

    assert_equal :ok, outcome.status
    profile = profile_for(user)
    assert_nil profile.picture
    assert_predicate profile.picture_storage_key, :present?
    assert_equal "image/webp", profile.picture_storage_content_type
    assert_predicate profile, :picture?
    assert_equal [ profile.picture_storage_key ], @r2.keys
    body = @r2.objects.values.first[:body]
    assert_equal profile.picture_sha256, Digest::SHA256.hexdigest(body)
    assert_equal profile.picture_bytes, body.bytesize
    assert_equal [ 128, 128 ], Vips::Image.webpload_buffer(body).then { |image| [ image.width, image.height ] }
    assert_equal body, profile.image_bytes
    assert_match(%r{\Aimages/avatar/\h{8}-}, profile.picture_storage_key)
  end

  test "flag on: the same picture on the next day's refresh is not put again" do
    user = slack_player
    r2_flag_on { refresh(user, red) }
    puts_before = @r2.requests_for(:put).size
    key = profile_for(user).picture_storage_key

    r2_flag_on { refresh(user, red, now: Time.current + 2.days) }

    assert_equal puts_before, @r2.requests_for(:put).size
    assert_equal key, profile_for(user).picture_storage_key
    assert_empty pending_keys
  end

  test "flag on: a changed picture gets a new object and the old one is queued for deletion" do
    user = slack_player
    r2_flag_on { refresh(user, red) }
    old_key = profile_for(user).picture_storage_key

    r2_flag_on { refresh(user, blue, now: Time.current + 2.days) }

    new_key = profile_for(user).picture_storage_key
    assert_not_equal old_key, new_key
    assert_equal [ old_key ], pending_keys
    ImageStore::Deletions.drain
    assert_equal [ new_key ], @r2.keys
  end

  test "flag off after R2: a changed picture goes to Postgres, the key is cleared and the old object is queued" do
    user = slack_player
    r2_flag_on { refresh(user, red) }
    old_key = profile_for(user).picture_storage_key

    refresh(user, blue, now: Time.current + 2.days)

    profile = profile_for(user)
    assert_nil profile.picture_storage_key
    assert_not_nil profile.picture
    assert_equal [ old_key ], pending_keys
  end

  test "flag on, R2 refusing the put: the current picture and name stay and the person is retried like after a network error" do
    user = slack_player
    refresh(user, red) # a picture in Postgres first
    before = profile_for(user)
    @r2.fail_all(:put, status: 403)

    log = r2_capture_log { r2_flag_on { refresh(user, blue, now: Time.current + 2.days) } }

    after = profile_for(user)
    assert_equal before.picture_sha256, after.picture_sha256
    assert_nil after.picture_storage_key
    assert_equal "error", after.status
    assert_equal 1, after.failure_count
    assert_predicate after.next_attempt_at, :present?
    assert_match(/SlackProfiles: picture not stored \(image storage forbidden\)/, log)
    assert_empty @r2.keys
  end

  test "flag on but R2 not configured: logged loudly, nothing lands in Postgres, the person is retried" do
    user = slack_player
    ENV.delete("R2_BUCKET")
    ImageStore.reset!

    log = r2_capture_log { r2_flag_on { refresh(user) } }

    profile = profile_for(user)
    assert_nil profile.picture
    assert_not_predicate profile, :picture?
    assert_equal "error", profile.status
    assert_match(/ERROR SlackProfiles: picture not stored \(image storage not_configured\)/, log)
  end

  test "Slack having no custom picture any more clears the R2 picture and queues its object" do
    user = slack_player
    r2_flag_on { refresh(user, red) }
    key = profile_for(user).picture_storage_key

    r2_flag_on { refresh(user, slack_router(info: slack_ok(custom: false)), now: Time.current + 2.days) }

    profile = profile_for(user)
    assert_not_predicate profile, :picture?
    assert_nil profile.picture_storage_key
    assert_nil profile.picture_storage_content_type
    assert_equal [ key ], pending_keys
  end

  test "turning off 'Use my Slack name and picture' wipes the R2 picture and queues its object" do
    user = slack_player
    r2_flag_on { refresh(user, red) }
    key = profile_for(user).picture_storage_key

    SlackProfiles::Choice.set(user, use_slack: false)

    profile = profile_for(user)
    assert_not_predicate profile, :picture?
    assert_nil profile.picture_storage_key
    assert_nil profile.display_name
    assert_equal [ key ], pending_keys
    ImageStore::Deletions.drain
    assert_empty @r2.keys
  end

  test "turning it off with a Postgres picture queues nothing" do
    user = slack_player
    refresh(user, red)

    SlackProfiles::Choice.set(user, use_slack: false)

    assert_not_predicate profile_for(user), :picture?
    assert_empty pending_keys
  end

  test "dogfood group: a player's picture stays in Postgres while only admins write to R2" do
    Flipper.enable_group(:r2_storage, :admins)
    user = slack_player

    refresh(user)

    assert_not_nil profile_for(user).picture
    assert_equal 0, @r2.request_count
  end

  test "a save that fails after the put queues the object for deletion" do
    user = slack_player
    failing_find = lambda do |id|
      SlackProfile.where(id: id).take!.tap { |profile| profile.define_singleton_method(:save!) { |*| raise ActiveRecord::StatementInvalid, "boom" } }
    end

    outcome = nil
    r2_flag_on { stub_method(SlackProfile, :find, failing_find) { outcome = refresh(user) } }

    assert_equal :error, outcome.status
    assert_equal 1, @r2.keys.size
    assert_equal @r2.keys, pending_keys
  end
end
