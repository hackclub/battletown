require "net/http"
require "json"

# The player's published Lapse timelapses that belong to a ship, for the review page. Which project a recording belongs to is never read from its
# title (free text) or guessed from its date. Lapse writes each recording into the player's Hackatime as heartbeats with category "timelapsing", the
# recording's Hackatime project as `project`, and `entity` "<title> (<timelapse id>)" (hackclub/lapse, routers/timelapse.ts). So the player's own
# heartbeats, read with the Hackatime connection Battletown already holds (GET /api/v1/users/my/heartbeats, `read` scope), say exactly which project each
# recording id was filed under. A recording is kept only when every one of its heartbeats is in one of the ship's Hackatime projects. One with no
# heartbeats (never sent to Hackatime) has no project, so it is hidden.
#
# The recording's page and its video file come from Lapse's public API (api.lapse.hackclub.com, no key): the Lapse profile is found by the player's
# Hackatime id, then its timelapses are listed. The video file (`playback_url`) plays inline on the review page (Lapse's own pages refuse to be framed:
# X-Frame-Options DENY). Cached for ten minutes. Never raises. `known` is false when either source could not answer (no Hackatime connection, Hackatime
# or Lapse down, a window too long to read): the page then says it could not check, rather than that there are no recordings.
module Lapse
  API = "https://api.lapse.hackclub.com/api".freeze
  PAGE = "https://lapse.hackclub.com".freeze
  TTL = 10.minutes
  MAX = 12
  MAX_DAYS = 62
  SPLIT_DEPTH = 5
  HEARTBEAT_TIMEOUT = 120
  CATEGORY = "timelapsing".freeze
  ENTITY_ID = /\(([\w-]{1,64})\)\z/

  Result = Data.define(:rows, :known)

  module_function

  # projects: the ship's Hackatime project names (exact match). from, to: Time. http: a callable taking a path and returning [status, body];
  # client_factory: a callable taking the Hackatime connection and returning a Hackatime::Client (both for tests).
  def timelapses(user, projects:, from:, to:, http: method(:fetch), client_factory: method(:hackatime_client))
    id = Telescreen.hackatime_id(user)
    names = Array(projects).map { |name| name.to_s.strip }.compact_blank.uniq
    connection = user&.hackatime_connection
    return Result.new([], false) unless id && connection && !connection.needs_reconnect?
    return Result.new([], true) if names.empty?

    filed = filed_recordings(connection, id, names, from, to, client_factory)
    return Result.new([], false) if filed.nil?

    listed = Rails.cache.fetch("lapse/timelapses/#{id}", expires_in: TTL, skip_nil: true) { list(id, http) }
    return Result.new([], false) if listed.nil?

    rows = listed.filter_map { |row| with_length(row.merge(filed[row[:id]])) if filed.key?(row[:id]) }.sort_by { |row| -row[:at] }.first(MAX)
    Result.new(rows, true)
  end

  # The recording's length in real seconds: what Hackatime counts for it, else the length Lapse says it is.
  def with_length(row)
    row.merge(length: [ row[:tracked].to_i, row[:duration].to_i ].find(&:positive?) || 0)
  end

  # The video file of one of the player's public recordings (https only), from the cached list; nil when it is not there.
  def playback_url(user, timelapse_id, http: method(:fetch))
    id = Telescreen.hackatime_id(user)
    return unless id

    listed = Rails.cache.fetch("lapse/timelapses/#{id}", expires_in: TTL, skip_nil: true) { list(id, http) }
    listed&.find { |row| row[:id] == timelapse_id.to_s }&.dig(:playback_url)
  end

  # { timelapse id => { at: the time of its first heartbeat, tracked: seconds Hackatime counts for it } } for the recordings made in the window whose heartbeats are all in `names`; nil when Hackatime
  # could not be read.
  def filed_recordings(connection, hackatime_id, names, from, to, client_factory)
    key = "lapse/filed/#{hackatime_id}/#{from.to_i}/#{to.to_i}/#{Digest::SHA1.hexdigest(names.sort.join("\u0000"))}"
    cached = Rails.cache.read(key)
    return cached if cached

    days = ((to.to_f - from.to_f) / 86_400.0).ceil
    return nil if days > MAX_DAYS

    client = client_factory.call(connection)
    seen = {}
    (0...[ days, 1 ].max).each do |day|
      first = from.to_f + day * 86_400
      heartbeats_between(client, first, [ first + 86_400 - 0.001, to.to_f ].min, SPLIT_DEPTH).each do |heartbeat|
        next unless heartbeat.is_a?(Hash)
        next unless heartbeat["category"].to_s == CATEGORY || heartbeat["editor"].to_s.casecmp?("lapse")

        recording = heartbeat["entity"].to_s.strip[ENTITY_ID, 1]
        time = Float(heartbeat["time"], exception: false)
        next unless recording && time

        entry = (seen[recording] ||= { projects: Set.new, times: [] })
        entry[:projects] << heartbeat["project"].to_s
        entry[:times] << time
      end
    end

    filed = seen.select { |_id, entry| entry[:projects].subset?(names.to_set) }.transform_values { |entry| { at: entry[:times].min, tracked: tracked_seconds(entry[:times]) } }
    Rails.cache.write(key, filed, expires_in: TTL)
    filed
  rescue Hackatime::Client::Error, JSON::ParserError
    nil
  end

  # The time Hackatime counts for heartbeats at these times: each gap to the next one, up to its two-minute timeout. This is the recording's real length
  # (the video is a sped-up timelapse, so its `duration` is much shorter) and what the per-recording split is sized to.
  def tracked_seconds(times)
    times.uniq.sort.each_cons(2).sum { |a, b| (b - a) <= HEARTBEAT_TIMEOUT ? (b - a) : 0 }.round
  end

  # The heartbeats between two instants (epoch seconds). Hackatime has no project or editor filter here and the client caps the size of a reply, so a
  # range that is too big is cut in half and asked for again, down to SPLIT_DEPTH cuts. Raises when it still does not fit.
  def heartbeats_between(client, first, last, depth)
    body = client.get_json("/api/v1/users/my/heartbeats", start_time: Time.at(first).utc.iso8601(3), end_time: Time.at(last).utc.iso8601(3))
    Array(body["heartbeats"])
  rescue Hackatime::Client::ResponseError => error
    raise unless error.code == "response_too_large" && depth.positive? && last - first > 1

    middle = (first + last) / 2.0
    heartbeats_between(client, first, middle, depth - 1) + heartbeats_between(client, middle + 0.001, last, depth - 1)
  end

  def hackatime_client(connection)
    Hackatime::Client.new(connection, max_response_bytes: 8.megabytes, read_timeout: 20)
  end

  # The player's public timelapses ([] when they have no profile or none), or nil when Lapse did not answer.
  def list(hackatime_id, http)
    code, body = http.call("/user/query?hackatimeId=#{hackatime_id}")
    return nil unless code && code < 500

    lapse_id = JSON.parse(body.to_s).dig("data", "user", "id") if code == 200
    return [] unless lapse_id.to_s.match?(/\A[\w-]{1,64}\z/)

    code, body = http.call("/timelapse/findByUser?user=#{lapse_id}")
    return (code && code < 500 ? [] : nil) unless code == 200

    Array(JSON.parse(body.to_s).dig("data", "timelapses")).filter_map { |row| present(row) }
  rescue JSON::ParserError
    nil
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
