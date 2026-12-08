require "net/http"
require "json"

# The player's published Lapse timelapses, from Lapse's public API (api.lapse.hackclub.com, no key): the Lapse profile is found by the player's Hackatime
# id, then its timelapses are listed. Only those made inside the ship's window are kept. Each carries the page on Lapse and the video file itself
# (`playback_url`), so the review page can play it inline (Lapse's own pages refuse to be framed: X-Frame-Options DENY). Cached for ten minutes. Never
# raises: when Lapse does not answer, or the player has no profile or no public recording, the answer is an empty list and the page says so.
module Lapse
  API = "https://api.lapse.hackclub.com/api".freeze
  PAGE = "https://lapse.hackclub.com".freeze
  TTL = 10.minutes
  MAX = 12

  module_function

  # from, to: Time. http: a callable taking a path and returning [status, body] (tests).
  def timelapses(user, from:, to:, http: method(:fetch))
    id = Telescreen.hackatime_id(user)
    return [] unless id

    all = Rails.cache.fetch("lapse/timelapses/#{id}", expires_in: TTL) { list(id, http) }
    all.select { |row| row[:at] && row[:at] >= from.to_f - 86_400 && row[:at] <= to.to_f + 86_400 }.first(MAX)
  end

  def list(hackatime_id, http)
    code, body = http.call("/user/query?hackatimeId=#{hackatime_id}")
    lapse_id = JSON.parse(body.to_s).dig("data", "user", "id") if code == 200
    return [] unless lapse_id.to_s.match?(/\A[\w-]{1,64}\z/)

    code, body = http.call("/timelapse/findByUser?user=#{lapse_id}")
    return [] unless code == 200

    Array(JSON.parse(body.to_s).dig("data", "timelapses")).filter_map { |row| present(row) }.sort_by { |row| -row[:at] }
  rescue JSON::ParserError
    []
  end

  def present(row)
    id = row["id"].to_s
    return unless id.match?(/\A[\w-]{1,64}\z/)

    playback = row["playbackUrl"].to_s
    { id: id, name: row["name"].to_s.first(120), at: row["createdAt"].to_f / 1000.0, duration: row["duration"].to_f, url: "#{PAGE}/timelapse/#{id}",
      playback_url: (playback if playback.start_with?("https://")) }
  end

  def fetch(path)
    uri = URI("#{API}#{path}")
    request = Net::HTTP::Get.new(uri)
    request["Accept"] = "application/json"
    request["User-Agent"] = "battletown-review"
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |connection| connection.request(request) }
    [ response.code.to_i, response.body ]
  rescue StandardError
    [ nil, nil ]
  end
end
