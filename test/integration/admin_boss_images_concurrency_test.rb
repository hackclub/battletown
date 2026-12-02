require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# Uploads that arrive together must not overrun the library cap (Bosses::ArtConfig max_library_images): every request passes the room check
# before any of them has saved, so the cap is enforced again under BossImage.with_library_lock. Real threads on real connections, so this
# commits (no wrapping transaction) and cleans up after itself; test_helper's own teardown clears the bosses, settings and names.
class AdminBossImagesConcurrencyTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  self.use_transactional_tests = false

  PATH = "/admin/bosses/images".freeze
  CAP = 3
  UPLOADS = 6

  setup do
    BossImage.delete_all
    # The test thread has the query cache on, and other threads' writes do not clear it: reads after the threads finished must hit the database.
    ActiveRecord::Base.connection_pool.disable_query_cache!
  end

  teardown do
    ActiveRecord::Base.connection_pool.enable_query_cache!
    AdminAuditEvent.where(action: "boss_image_added").delete_all
    BossImage.delete_all
  end

  # One signed-in session per thread, made before the race starts.
  def admin_sessions(count)
    user = users(:onboarded)
    ENV["ADMIN_HCA_UIDS"] = user.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: user.hca_uid, extra: { raw_info: {} })
    Array.new(count) do
      open_session.tap do |session|
        session.post "/auth/hack_club"
        session.follow_redirect!
      end
    end
  end

  test "more simultaneous uploads than the library has room for never save more than the cap" do
    config = Bosses::ArtConfig.current.with(max_library_images: CAP)
    sessions = admin_sessions(UPLOADS)
    files = Array.new(UPLOADS) { |index| upload_file(png_bytes(40, 20, [ 10 * (index + 1), 40, 90 ]), name: "p#{index}.png") }

    stub_method(Bosses::ArtConfig, :current, -> { config }) do
      gate = Queue.new
      threads = sessions.zip(files).map do |session, file|
        Thread.new do
          gate.pop
          session.post PATH, params: { boss_image: { files: [ file ] } }
          session.response.status
        rescue StandardError => error
          error
        ensure
          ActiveRecord::Base.connection_pool.release_connection
        end
      end
      UPLOADS.times { gate << :go }
      statuses = threads.map(&:value)

      assert_equal [], statuses.grep(Exception), "no request may fail with an error"
      assert_equal CAP, BossImage.count, "the cap holds however the uploads interleave"
      assert_equal CAP, statuses.count(303), statuses.inspect
      assert_equal UPLOADS - CAP, statuses.count(422), statuses.inspect
      assert_equal CAP, AdminAuditEvent.where(action: "boss_image_added").count
    end
  end
end
