require "test_helper"
require_relative "../../support/ships_test_support"

# Category time is a split of the total: scattered AI (or designing) heartbeats never absorb the coding between them, a tied instant counts as coding, and
# nothing coded after the ship was sent is in the figures.
class Ships::AiCodingSplitTest < ActiveSupport::TestCase
  include ShipsTestSupport

  START = Time.utc(2026, 11, 9, 10).to_i
  SENT = Time.utc(2026, 11, 9, 20)

  # Answers as Hackatime does: project_time gives a tied instant to the row stored last; the filtered stats call bridges over the other categories.
  class FakeHackatime
    attr_reader :paths

    def initialize(beats, project:, fail_heartbeats: false)
      @beats = beats
      @project = project
      @fail_heartbeats = fail_heartbeats
      @paths = []
    end

    def get_json(path, params = {})
      @paths << path
      case path
      when "/api/v1/authenticated/project_time"
        inside = sorted.select { |time, _| time >= params[:start_date] && time < params[:end_date] }
        ai = inside.each_cons(2).sum { |(a, category), (b, _)| category == "ai coding" ? [ b - a, 120 ].min : 0 }
        { "ai_seconds" => ai, "lapse_seconds" => 0 }
      when "/api/v1/users/my/stats"
        times = sorted.filter_map { |time, category| time if category == params[:filter_by_category] }
        { "total_seconds" => times.each_cons(2).sum { |a, b| [ b - a, 120 ].min } }
      when "/api/v1/my/heartbeats"
        raise Hackatime::Client::ResponseError, "http_500" if @fail_heartbeats

        range = Time.iso8601(params[:start_time]).to_f..Time.iso8601(params[:end_time]).to_f
        mine = @beats.each_with_index.map { |(time, category, entity), id| { "id" => id, "time" => time, "category" => category, "entity" => entity, "project" => @project } }
        { "heartbeats" => (mine + [ { "id" => 999, "time" => START + 1, "category" => "designing", "project" => "someone-else" } ]).select { range.cover?(it["time"]) } }
      end
    end

    def sorted = @beats.each_with_index.sort_by { |(time, _), id| [ time, id ] }.map(&:first)
  end

  setup do
    @user = users(:onboarded)
    @connection = @user.hackatime_connection || HackatimeConnection.create!(user: @user, hackatime_uid: "9191", access_token: "t" * 20, scopes: "profile read", connected_at: Time.current)
    project = make_project(@user)
    date = Date.new(2026, 11, 9)
    HackatimeDayWindow.create!(user: @user, local_date: date, starts_at: date.in_time_zone("UTC"), ends_at: date.in_time_zone("UTC") + 1.day, hackatime_uid: @connection.hackatime_uid.to_s)
    travel_to(SENT) do
      code(@user, date, 2 * HOUR)
      @ship = submit_ship(project)
    end
    @ship.update_columns(ai_coding_seconds: nil, art_seconds: nil, lapse_seconds: nil)
    @name = @ship.hackatime_projects.first
  end

  def fetch(beats, **options)
    fake = FakeHackatime.new(beats, project: @name, **options)
    Ships::AiCoding.fetch!(@ship, client_factory: ->(_) { fake })
    @ship.reload
    fake
  end

  def figures = [ @ship.ai_coding_seconds, @ship.art_seconds, @ship.lapse_seconds ]

  # A heartbeat a minute for an hour, every third one in `category`.
  def interleaved(category) = (0..60).map { |i| [ START + i * 60, (i % 3).zero? ? category : "coding" ] }

  test "interleaved AI heartbeats take only their own share" do
    fetch(interleaved("ai coding"))
    assert_equal [ 1200, 0, 0 ], figures
    assert_not Ships::Limits.for(@ship).over_third?
  end

  test "interleaved designing is split gap by gap, not bridged" do
    fetch(interleaved("designing"))
    assert_equal [ 0, 1200, 0 ], figures
  end

  test "a Lapse clip is art and Lapse" do
    fetch([ [ START, "timelapsing", "Clip (abc123)" ], [ START + 60, "coding" ] ] + [ [ START + 90, "ai coding" ], [ START + 100, "coding" ] ])
    assert_equal [ 10, 60, 60 ], figures
  end

  test "a tied instant counts as coding, whichever heartbeat was stored last" do
    pairs = (0..10).map { |i| [ START + i * 60, "coding" ] }.zip((0..10).map { |i| [ START + i * 60, "ai coding" ] })
    [ pairs.flat_map { it }, pairs.flat_map(&:reverse) ].each do |beats|
      @ship.update_columns(ai_coding_seconds: nil)
      fetch(beats)
      assert_equal 0, @ship.ai_coding_seconds
    end
  end

  test "a gap over the timeout belongs to the heartbeat that starts the next session" do
    fetch([ [ START, "coding" ], [ START + 60, "coding" ], [ START + 1000, "designing" ], [ START + 1030, "coding" ], [ START + 1060, "designing" ], [ START + 1070, "designing" ] ])
    assert_equal 120 + 30 + 10, @ship.art_seconds
  end

  test "heartbeats after the ship was sent are not in the figures" do
    sent = SENT.to_i
    fetch([ [ sent - 120, "coding" ], [ sent - 60, "ai coding" ], [ sent, "coding" ], [ sent + 60, "ai coding" ], [ sent + 120, "designing" ], [ sent + 180, "coding" ] ])
    assert_equal [ 60, 0, 0 ], figures
  end

  test "no AI, Lapse or designing reads no raw heartbeats" do
    fake = fetch(interleaved("coding"))
    assert_equal [ 0, 0, 0 ], figures
    assert_not_includes fake.paths, "/api/v1/my/heartbeats"
  end

  test "unreadable heartbeats leave the figures unknown rather than keep a figure that may count ties as AI" do
    fetch(interleaved("ai coding"), fail_heartbeats: true)
    assert_equal [ nil, nil, nil ], figures
  end
end
