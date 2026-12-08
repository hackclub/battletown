require "test_helper"

class LapseTest < ActiveSupport::TestCase
  test "keeps the timelapses made in the window and plays them from their video file" do
    from = Time.utc(2026, 12, 1)
    to = Time.utc(2026, 12, 7)
    user = Struct.new(:hackatime_connection).new(Struct.new(:hackatime_uid).new("42"))
    calls = []
    http = lambda do |path|
      calls << path
      if path.start_with?("/user/query") then [ 200, { ok: true, data: { user: { id: "u1" } } }.to_json ]
      else [ 200, { ok: true, data: { timelapses: [
        { id: "t1", name: "Level 2", createdAt: Time.utc(2026, 12, 3).to_f * 1000, duration: 900, playbackUrl: "https://cdn.example/t1.mp4" },
        { id: "t2", name: "Old", createdAt: Time.utc(2026, 10, 3).to_f * 1000, duration: 10, playbackUrl: "http://insecure.example/t2.mp4" }
      ] } }.to_json ]
      end
    end

    Rails.cache.clear
    rows = Lapse.timelapses(user, from: from, to: to, http: http)
    assert_equal [ "t1" ], rows.map { |row| row[:id] }
    assert_equal "https://lapse.hackclub.com/timelapse/t1", rows.first[:url]
    assert_equal "https://cdn.example/t1.mp4", rows.first[:playback_url]
    assert_equal [ "/user/query?hackatimeId=42", "/timelapse/findByUser?user=u1" ], calls
  end

  test "answers an empty list when Lapse does not answer or the player has no id" do
    Rails.cache.clear
    user = Struct.new(:hackatime_connection).new(Struct.new(:hackatime_uid).new("43"))
    assert_empty Lapse.timelapses(user, from: Time.current, to: Time.current, http: ->(_) { [ nil, nil ] })
    assert_empty Lapse.timelapses(Struct.new(:hackatime_connection).new(nil), from: Time.current, to: Time.current, http: ->(_) { flunk })
  end
end
