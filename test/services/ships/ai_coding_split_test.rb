require "test_helper"
require_relative "../../support/ships_test_support"

# Category time is a split of the total: scattered AI (or designing) heartbeats never absorb the coding between them.
class Ships::AiCodingSplitTest < ActiveSupport::TestCase
  include ShipsTestSupport

  START = Time.utc(2026, 11, 9, 10).to_i

  # Answers as Hackatime does: project_time splits each gap; the filtered stats call bridges over the other categories.
  class FakeHackatime
    attr_reader :paths

    def initialize(beats, project:, split:, fail_heartbeats: false)
      @beats = beats
      @project = project
      @split = split
      @fail_heartbeats = fail_heartbeats
      @paths = []
    end

    def get_json(path, params = {})
      @paths << path
      case path
      when "/api/v1/authenticated/project_time" then @split
      when "/api/v1/users/my/stats"
        times = @beats.filter_map { |time, category| time if category == params[:filter_by_category] }
        { "total_seconds" => times.each_cons(2).sum { |a, b| [ b - a, 120 ].min } }
      when "/api/v1/my/heartbeats"
        raise Hackatime::Client::ResponseError, "http_500" if @fail_heartbeats

        { "heartbeats" => @beats.each_with_index.map { |(time, category), id| { "id" => id, "time" => time, "category" => category, "project" => @project } } +
                          [ { "id" => 999, "time" => START + 1, "category" => "designing", "project" => "someone-else" } ] }
      end
    end
  end

  setup do
    @user = users(:onboarded)
    @connection = @user.hackatime_connection || HackatimeConnection.create!(user: @user, hackatime_uid: "9191", access_token: "t" * 20, scopes: "profile read", connected_at: Time.current)
    project = make_project(@user)
    date = Date.new(2026, 11, 9)
    HackatimeDayWindow.create!(user: @user, local_date: date, starts_at: date.in_time_zone("UTC"), ends_at: date.in_time_zone("UTC") + 1.day, hackatime_uid: @connection.hackatime_uid.to_s)
    travel_to(Time.utc(2026, 11, 9, 20)) do
      code(@user, date, 2 * HOUR)
      @ship = submit_ship(project)
    end
    @ship.update_columns(ai_coding_seconds: nil, art_seconds: nil, lapse_seconds: nil)
    @name = @ship.hackatime_projects.first
  end

  def fetch(beats, split:, **options)
    fake = FakeHackatime.new(beats, project: @name, split: split, **options)
    Ships::AiCoding.fetch!(@ship, client_factory: ->(_) { fake })
    @ship.reload
    fake
  end

  # A heartbeat a minute for an hour, every third one in `category`.
  def interleaved(category) = (0..60).map { |i| [ START + i * 60, (i % 3).zero? ? category : "coding" ] }

  test "interleaved AI heartbeats take only their own share, from Hackatime's split" do
    fake = fetch(interleaved("ai coding"), split: { "total_seconds" => 3600, "ai_seconds" => 1200, "lapse_seconds" => 0 })
    assert_equal [ 1200, 0, 0 ], [ @ship.ai_coding_seconds, @ship.art_seconds, @ship.lapse_seconds ]
    assert_not Ships::Limits.for(@ship).over_third?
    assert_not_includes fake.paths, "/api/v1/my/heartbeats"
  end

  test "interleaved designing is split gap by gap, not bridged" do
    fetch(interleaved("designing"), split: { "total_seconds" => 3600, "ai_seconds" => 0, "lapse_seconds" => 0 })
    assert_equal 1200, @ship.art_seconds
  end

  test "a gap over the timeout belongs to the heartbeat that starts the next session" do
    beats = [ [ START, "coding" ], [ START + 60, "coding" ], [ START + 1000, "designing" ], [ START + 1030, "coding" ] ]
    fetch(beats + [ [ START + 1060, "designing" ], [ START + 1070, "designing" ] ], split: { "total_seconds" => 250, "ai_seconds" => 0, "lapse_seconds" => 0 })
    assert_equal 120 + 30 + 10, @ship.art_seconds
  end

  test "art and AI never add past the total" do
    fetch(interleaved("designing"), split: { "total_seconds" => 3600, "ai_seconds" => 3000, "lapse_seconds" => 100 })
    assert_equal 600, @ship.art_seconds
  end

  test "unreadable heartbeats keep the AI figure and leave art unknown" do
    fetch(interleaved("designing"), split: { "total_seconds" => 3600, "ai_seconds" => 60, "lapse_seconds" => 0 }, fail_heartbeats: true)
    assert_equal [ 60, nil, nil ], [ @ship.ai_coding_seconds, @ship.art_seconds, @ship.lapse_seconds ]
  end
end
