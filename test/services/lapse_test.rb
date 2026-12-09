require "test_helper"

class LapseTest < ActiveSupport::TestCase
  FROM = Time.utc(2026, 12, 1)
  TO = Time.utc(2026, 12, 3)

  Connection = Struct.new(:hackatime_uid, :needs_reconnect) do
    def needs_reconnect? = needs_reconnect
  end

  # A client answering GET /api/v1/users/my/heartbeats from a block that gets the requested [first, last] in epoch seconds.
  class FakeClient
    attr_reader :asked

    def initialize(&answer)
      @answer = answer
      @asked = []
    end

    def get_json(path, params = {})
      raise "unexpected #{path}" unless path == "/api/v1/users/my/heartbeats"

      range = [ Time.iso8601(params[:start_time]).to_f, Time.iso8601(params[:end_time]).to_f ]
      @asked << range
      @answer.call(*range)
    end
  end

  setup { Rails.cache.clear }

  def user(uid = "42", needs_reconnect: false)
    Struct.new(:hackatime_connection).new(Connection.new(uid, needs_reconnect))
  end

  def beat(id, project, at, title: "Level 2", category: "timelapsing")
    { "entity" => "#{title} (#{id})", "project" => project, "category" => category, "editor" => "lapse", "time" => at.to_f }
  end

  # Lapse's public API for a player with two recordings, t1 and t2.
  def lapse_http(calls = [])
    lambda do |path|
      calls << path
      if path.start_with?("/user/query") then [ 200, { ok: true, data: { user: { id: "u1" } } }.to_json ]
      else [ 200, { ok: true, data: { timelapses: [
        { id: "t1", name: "Level 2", createdAt: Time.utc(2026, 12, 3).to_f * 1000, duration: 900, playbackUrl: "https://cdn.example/t1.mp4" },
        { id: "t2", name: "Rocket", createdAt: Time.utc(2026, 12, 3).to_f * 1000, duration: 60, playbackUrl: "http://insecure.example/t2.mp4" }
      ] } }.to_json ]
      end
    end
  end

  def timelapses(client, projects: [ "rocket" ], user: self.user, http: lapse_http)
    Lapse.timelapses(user, projects: projects, from: FROM, to: TO, http: http, client_factory: ->(_connection) { client })
  end

  test "keeps a recording whose heartbeats are in the ship's project, with its video file, placed where it was recorded" do
    calls = []
    client = FakeClient.new { |first, _last| first == FROM.to_f ? { "heartbeats" => [ beat("t1", "rocket", FROM + 3600), beat("t1", "rocket", FROM + 3000) ] } : { "heartbeats" => [] } }

    result = Lapse.timelapses(user, projects: [ "rocket" ], from: FROM, to: TO, http: lapse_http(calls), client_factory: ->(_) { client })

    assert result.known
    assert_equal [ "t1" ], result.rows.map { |row| row[:id] }
    assert_equal "https://lapse.hackclub.com/timelapse/t1", result.rows.first[:url]
    assert_equal "https://cdn.example/t1.mp4", result.rows.first[:playback_url]
    assert_equal (FROM + 3000).to_f, result.rows.first[:at]
    assert_equal [ "/user/query?hackatimeId=42", "/timelapse/findByUser?user=u1" ], calls
  end

  test "gives each recording the time Hackatime counts for it: gaps over two minutes are not work" do
    beats = [ 0, 60, 120, 4000, 4060 ].map { |offset| beat("t1", "rocket", FROM + offset) }
    client = FakeClient.new { |first, _last| first == FROM.to_f ? { "heartbeats" => beats } : { "heartbeats" => [] } }

    assert_equal [ 180 ], timelapses(client).rows.map { |row| row[:tracked] }
  end

  test "never matches on the title: a recording named after the project but filed under another is hidden" do
    client = FakeClient.new { |_first, _last| { "heartbeats" => [ beat("t1", "other-game", FROM + 60, title: "rocket"), beat("t2", "rocket", FROM + 120, title: "Level 2") ] } }

    result = timelapses(client)

    assert result.known
    assert_equal [ "t2" ], result.rows.map { |row| row[:id] }
  end

  test "hides a recording with no heartbeats, and one whose heartbeats are not all in the ship's projects" do
    client = FakeClient.new { |_first, _last| { "heartbeats" => [ beat("t2", "rocket", FROM + 60), beat("t2", "side-quest", FROM + 90) ] } }

    result = timelapses(client)

    assert result.known
    assert_empty result.rows
  end

  test "ignores heartbeats that are not Lapse recordings, even when the file name ends in parentheses" do
    coding = { "entity" => "/src/main (t1)", "project" => "rocket", "category" => "coding", "editor" => "vscode", "time" => (FROM + 60).to_f }
    client = FakeClient.new { |_first, _last| { "heartbeats" => [ coding ] } }

    assert_empty timelapses(client).rows
  end

  test "asks for a day at a time and cuts a reply that is too big in half" do
    client = FakeClient.new do |first, last|
      raise Hackatime::Client::ResponseError, "response_too_large" if first == FROM.to_f && last > first + 50_000

      { "heartbeats" => first < FROM.to_f + 43_200 && last >= FROM.to_f + 3000 ? [ beat("t1", "rocket", FROM + 3000) ] : [] }
    end

    result = timelapses(client)

    assert result.known
    assert_equal [ "t1" ], result.rows.map { |row| row[:id] }
    assert_operator client.asked.size, :>, 2
  end

  test "says it could not check, and lists nothing, when Hackatime or Lapse does not answer or the player has no connection" do
    failing = FakeClient.new { |_first, _last| raise Hackatime::Client::RetryableError, "timeout" }
    refute timelapses(failing).known
    assert_empty timelapses(failing).rows

    gives_up = FakeClient.new { |_first, _last| raise Hackatime::Client::ResponseError, "response_too_large" }
    refute timelapses(gives_up).known

    working = FakeClient.new { |_first, _last| { "heartbeats" => [ beat("t1", "rocket", FROM + 60) ] } }
    Rails.cache.clear
    refute timelapses(working, http: ->(_) { [ nil, nil ] }).known

    refute timelapses(working, user: user(needs_reconnect: true)).known
    refute timelapses(working, user: Struct.new(:hackatime_connection).new(nil)).known
  end

  test "says nothing was found, not that it could not check, for a ship with no projects or a player without a Lapse profile" do
    client = FakeClient.new { |_first, _last| flunk }
    result = timelapses(client, projects: [])
    assert result.known
    assert_empty result.rows

    working = FakeClient.new { |_first, _last| { "heartbeats" => [] } }
    no_profile = timelapses(working, http: ->(_) { [ 200, { ok: true, data: {} }.to_json ] })
    assert no_profile.known
    assert_empty no_profile.rows
  end
end
