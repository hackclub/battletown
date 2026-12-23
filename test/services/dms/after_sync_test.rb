require "test_helper"
require_relative "../../support/notifications_helper"

class Dms::AfterSyncTest < ActiveSupport::TestCase
  include NotificationsHelper

  Step = Struct.new(:name, :log, :fails) do
    def call(user, now:)
      log << [ name, user, now ]
      raise "boom" if fails
    end
  end

  setup do
    @user = create_user
    @now = Time.utc(2026, 12, 9, 12, 0)
  end

  test "the steps are an ordered list: conversions first, then the decider that picks at most one message" do
    assert_equal [ Dms::Conversions, Dms::Pacing::Decider ], Dms::AfterSync::STEPS
  end

  test "each step runs in order with the player and the time" do
    log = []
    Dms::AfterSync.call(@user, now: @now, steps: [ Step.new("a", log, false), Step.new("b", log, false) ])
    assert_equal [ [ "a", @user, @now ], [ "b", @user, @now ] ], log
  end

  test "one failing step is reported and does not stop the others or raise" do
    log = []
    reported = []
    subscriber = Class.new { define_method(:report) { |error, **opts| reported << [ error.message, opts[:context] ] } }.new
    Rails.error.subscribe(subscriber)
    begin
      assert_nothing_raised do
        Dms::AfterSync.call(@user, now: @now, steps: [ Step.new("a", log, true), Step.new("b", log, false), Step.new("c", log, true) ])
      end
    ensure
      Rails.error.unsubscribe(subscriber)
    end

    assert_equal %w[a b c], log.map(&:first)
    assert_equal 2, reported.size
    assert_equal "boom", reported.first.first
  end

  test "the default steps all run, each with the player and the time" do
    calls = Dms::AfterSync::STEPS.to_h { |step| [ step, [] ] }
    begin
      originals = Dms::AfterSync::STEPS.to_h { |step| [ step, step.method(:call) ] }
      Dms::AfterSync::STEPS.each { |step| step.define_singleton_method(:call) { |*args, **opts| calls[self] << [ args, opts ]; nil } }
      Dms::AfterSync.call(@user, now: @now)
    ensure
      originals.each { |step, original| step.define_singleton_method(:call, original) }
    end

    calls.each_value { |seen| assert_equal [ [ [ @user ], { now: @now } ] ], seen }
  end
end
