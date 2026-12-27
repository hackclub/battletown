require "test_helper"
require_relative "../../support/notifications_helper"

class Ops::RevisionTest < ActiveSupport::TestCase
  include NotificationsHelper

  teardown { Ops::Revision.reset! }

  test "reads the revision from the environment, shortened" do
    with_env("GIT_SHA" => "abcdef0123456789abcdef", "SOURCE_VERSION" => nil, "REVISION" => nil) do
      Ops::Revision.reset!
      assert_equal "abcdef012345", Ops::Revision.current
    end
  end

  test "a job run records the revision of the process that ran it" do
    with_env("GIT_SHA" => "feedface0001") do
      Ops::Revision.reset!
      JobRun.record("game:settle") { |_counts| }
    end

    assert_equal "feedface0001", JobRun.where(name: "game:settle").last.revision
  end

  test "the web records its revision once and keeps the time it changed" do
    with_env("GIT_SHA" => "aaaaaaaa0001") do
      Ops::Revision.reset!
      Ops::Revision.record_boot(now: Time.utc(2026, 12, 21, 9))
      Ops::Revision.record_boot(now: Time.utc(2026, 12, 21, 10))
      assert_equal [ "aaaaaaaa0001", Time.utc(2026, 12, 21, 9) ], Ops::Revision.web
    end
    with_env("GIT_SHA" => "bbbbbbbb0002") do
      Ops::Revision.reset!
      Ops::Revision.record_boot(now: Time.utc(2026, 12, 21, 11))
      assert_equal [ "bbbbbbbb0002", Time.utc(2026, 12, 21, 11) ], Ops::Revision.web
    end
  end

  test "recording the boot never raises" do
    with_env("GIT_SHA" => "cccccccc0003") do
      Ops::Revision.reset!
      stub_method(OpsState, :write, ->(*, **) { raise ActiveRecord::StatementInvalid }) { assert_nil Ops::Revision.record_boot }
    end
  end
end
