module Github
  # The commits a player made (today in their local day, or since a time) on their active project's repository, for the dashboard's commit step. They are found through the
  # player's own GitHub connection (their token, `author=<their login>`), cached for a minute. Never raises: any answer GitHub will not give is "no commits
  # found" (status :error), so a failed check can never break the dashboard. The player can always skip instead.
  #
  #   status    :off (no GitHub app set up), :no_connection, :no_repo (the project has no link), :not_github (its link is to another git host: nothing to
  #             look up, the player says "I've committed" instead), :not_found (GitHub answered 404: the repository is private, renamed or gone, so no commit
  #             can be seen), :ok or :error (GitHub could not be asked or did not answer: not a "no commits")
  #   commits   [{ message (first line, 120 characters), at (epoch seconds) }], newest first
  Result = Data.define(:status, :commits, :repo) do
    def count = commits.size
    def connected? = !%i[off no_connection].include?(status)
  end

  module Commits
    TTL = 1.minute
    MAX = 100

    module_function

    # `date` is the player's local date; `fresh` skips the cache ("Check again"); `quick` is for the page render (tight timeouts, Github::Api).
    def today(user:, project:, date:, fresh: false, quick: false)
      zone = Hours::Days.zone(user.time_zone)
      from = zone.local(date.year, date.month, date.day).beginning_of_day
      between(user: user, project: project, from: from, to: from + 1.day, fresh: fresh, quick: quick)
    end

    # The player's commits from `from` until now, newest first: how the dashboard finds the last commit (it may be from an earlier day).
    def since(user:, project:, from:, fresh: false, quick: false)
      between(user: user, project: project, from: from, to: Time.current + 1.minute, fresh: fresh, quick: quick)
    end

    def between(user:, project:, from:, to:, fresh: false, quick: false)
      return result(:off) unless Config.enabled?

      connection = user.github_connection
      return result(:no_connection) if connection.nil? || connection.needs_reconnect?

      return result(:no_repo) if project&.repo_url.blank?

      repo = repo_path(project.repo_url)
      return result(:not_github) unless repo

      if DevFake.active?(connection)
        commits = DevFake.commits(user).select { |commit| commit[:author].casecmp?(connection.login) && commit[:at] >= from.to_f && commit[:at] < to.to_f }
        return Result.new(status: :ok, commits: shape(commits), repo: repo)
      end

      key = "github-commits/#{user.id}/#{repo}/#{from.to_i / 60}/#{connection.updated_at.to_i}"
      Rails.cache.delete(key) if fresh
      Rails.cache.fetch(key, expires_in: TTL) { fetch(connection, repo, from, to, quick: quick) }
    rescue StandardError
      result(:error, repo: repo)
    end

    # "owner/repo" for a GitHub link, nil for any other host's link.
    def repo_path(repo_url)
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(repo_url).to_s)
      "#{match[:owner]}/#{match[:repo]}" if match
    end

    def fetch(connection, repo, from, to, quick: false)
      query = { author: connection.login, since: from.utc.iso8601, until: to.utc.iso8601, per_page: MAX }.to_query
      code, body = Api.get("/repos/#{repo}/commits?#{query}", token: connection.access_token, user_agent: "battletown-commits", quick: quick)
      connection.mark_needs_reconnect! if code == 401
      return result(:not_found, repo: repo) if code == 404
      return result(:error, repo: repo) unless code == 200

      rows = Array(JSON.parse(body.to_s)).select { |row| row.dig("author", "login").to_s.casecmp?(connection.login) }
      commits = rows.filter_map do |row|
        at = Time.zone.parse(row.dig("commit", "committer", "date").to_s)&.to_f
        { message: row.dig("commit", "message").to_s, at: at } if at
      end
      Result.new(status: :ok, commits: shape(commits), repo: repo)
    rescue JSON::ParserError
      result(:error, repo: repo)
    end

    def shape(commits)
      commits.sort_by { |commit| -commit[:at] }.map { |commit| { message: commit[:message].lines.first.to_s.strip.first(120), at: commit[:at] } }
    end

    def result(status, repo: nil) = Result.new(status: status, commits: [], repo: repo)
  end
end
