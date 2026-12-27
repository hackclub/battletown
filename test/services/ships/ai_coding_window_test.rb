require "test_helper"
require_relative "../../support/ships_test_support"

# The stats window Ships::AiCoding asks Hackatime for: whole local days, but never time the previous ship already counted.
class Ships::AiCodingWindowTest < ActiveSupport::TestCase
  include ShipsTestSupport

  class FakeClient
    attr_reader :starts

    def initialize = @starts = []

    def get_json(path, start_date:, **)
      return { "total_seconds" => 0 } unless path.end_with?("project_time")

      @starts << Time.at(start_date).utc.iso8601(3)
      { "total_seconds" => 60, "ai_seconds" => 0, "lapse_seconds" => 0 }
    end
  end

  setup do
    @user = users(:onboarded)
    @connection = @user.hackatime_connection || HackatimeConnection.create!(user: @user, hackatime_uid: "9191", access_token: "t" * 20, scopes: "profile read", connected_at: Time.current)
    @project = make_project(@user)
    (Date.new(2026, 11, 9)..Date.new(2026, 11, 12)).each do |date|
      HackatimeDayWindow.create!(user: @user, local_date: date, starts_at: date.in_time_zone("UTC"), ends_at: date.in_time_zone("UTC") + 1.day, hackatime_uid: @connection.hackatime_uid.to_s)
    end
  end

  def fetch(ship)
    client = FakeClient.new
    ship.update_columns(ai_coding_seconds: nil, art_seconds: nil, lapse_seconds: nil)
    Ships::AiCoding.fetch!(ship.reload, client_factory: ->(_) { client })
    client.starts.uniq
  end

  def ship_on(first, last, sent_at)
    travel_to(sent_at) do
      code(@user, first, HOUR)
      code(@user, last, HOUR) unless last == first
      submit_ship(@project)
    end
  end

  test "a first ship asks from the start of its first day" do
    ship = ship_on(Date.new(2026, 11, 9), Date.new(2026, 11, 10), Time.utc(2026, 11, 10, 20))
    assert_equal [ "2026-11-09T00:00:00.000Z" ], fetch(ship)
  end

  test "a ship that shares its first day with the previous ship asks only from when that ship was sent" do
    first = ship_on(Date.new(2026, 11, 9), Date.new(2026, 11, 10), Time.utc(2026, 11, 10, 8))
    second = ship_on(Date.new(2026, 11, 10), Date.new(2026, 11, 11), Time.utc(2026, 11, 11, 20))
    assert_equal first.window_end_date, second.window_start_date
    assert_equal [ Time.at(first.submitted_at.to_f.ceil).utc.iso8601(3) ], fetch(second)
  end

  test "a ship that starts on a later day than the previous one ends asks from the start of its first day" do
    ship_on(Date.new(2026, 11, 9), Date.new(2026, 11, 9), Time.utc(2026, 11, 9, 20))
    second = ship_on(Date.new(2026, 11, 11), Date.new(2026, 11, 12), Time.utc(2026, 11, 12, 20))
    assert_equal [ "2026-11-11T00:00:00.000Z" ], fetch(second)
  end
end
