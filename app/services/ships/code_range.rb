module Ships
  # The code this ship added, as a range of commits, for the admin MCP's get_ship: what a reviewer (or a pre-review) must read to judge "did this ship add
  # that?" instead of what was already in the repository. Same GitHub client, timeouts and ten-minute cache as the other GitHub reads; never raises.
  #
  #   base_sha     the default branch's newest commit at or before the window's start (the code as it stood when the previous ship ended); nil when the repository
  #                had no commit yet (a first ship: everything in the repository is new, diff against the empty tree)
  #   head_sha     the default branch's newest commit inside the window, nil when there is none
  #   compare_url  GitHub's compare page for the two, nil without both
  #   files        [{ name, status, additions, deletions }] changed between them (GitHub gives at most 300; `files_truncated` and the cap of 200 say so), nil when
  #                it could not be fetched; `total_commits` and `total_files` count the range
  #   notes        what was not available, in plain sentences
  # Only the default branch is read: work on other branches does not appear until it is merged.
  module CodeRange
    TTL = 10.minutes
    MAX_FILES = 200

    module_function

    def call(ship, activity, http: Github::Api.method(:get))
      Rails.cache.fetch("ship-code-range/#{ship.id}/#{ship.repo_url}/#{activity[:from].to_i}/#{activity[:to].to_i}", expires_in: TTL) { build(ship, activity, http) }
    end

    def build(ship, activity, http)
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      return empty("The repository is not on GitHub, so the code range was not worked out; clone it and read the history yourself.") unless match
      return empty("The repository is not public (or GitHub would not say), so the code range was not read.") unless activity[:repo] == "public"

      path = "/repos/#{match[:owner]}/#{match[:repo]}"
      base = newest(http, path, until: Time.zone.at(activity[:from].to_f).utc.iso8601)
      head = newest(http, path, until: Time.zone.at(activity[:to].to_f).utc.iso8601, since: Time.zone.at(activity[:from].to_f).utc.iso8601)
      notes = []
      notes << "GitHub would not list the commits before the window, so the base is unknown." if base == :error
      notes << "GitHub would not list the commits in the window, so the head is unknown." if head == :error
      base = nil if base == :error
      head = nil if head == :error
      notes << "No commit existed before this ship's window: the whole repository is new (diff against the empty tree)." if base.nil? && notes.empty?
      notes << "No commit on the default branch inside the window: nothing was added there." if head.nil? && notes.none? { it.include?("head is unknown") }
      result = { base_sha: base, head_sha: head, compare_url: (head && base ? "https://github.com/#{match[:owner]}/#{match[:repo]}/compare/#{base}...#{head}" : nil),
                 files: nil, files_truncated: false, total_files: nil, total_commits: nil, notes: notes }
      return result unless base && head && base != head

      code, body = http.call("#{path}/compare/#{base}...#{head}")
      return result.merge(notes: notes + [ "GitHub would not return the comparison; use the compare_url or clone and diff." ]) unless code == 200

      data = JSON.parse(body.to_s)
      files = Array(data["files"]).map { { name: it["filename"], status: it["status"], additions: it["additions"], deletions: it["deletions"] } }
      result.merge(files: files.first(MAX_FILES), files_truncated: files.size > MAX_FILES || files.size >= 300, total_files: files.size, total_commits: data["total_commits"] || data["ahead_by"])
    rescue JSON::ParserError
      empty("GitHub's comparison could not be read.")
    end

    # The sha of the default branch's newest commit before `until` (and after `since`, when given); nil when there is none, :error when GitHub would not say.
    def newest(http, path, **window)
      code, body = http.call("#{path}/commits?#{{ per_page: 1, **window }.to_query}")
      return :error unless code == 200

      Array(JSON.parse(body.to_s)).first&.dig("sha")
    rescue JSON::ParserError
      :error
    end

    def empty(note) = { base_sha: nil, head_sha: nil, compare_url: nil, files: nil, files_truncated: false, total_files: nil, total_commits: nil, notes: [ note ] }
  end
end
