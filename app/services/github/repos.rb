module Github
  # The repositories the player can pick for their project in the commit pop-up: their own GitHub repositories, newest pushed first, found through their
  # GitHub connection (their token) and cached for a minute like Github::Commits. The OAuth scope is read:user, so GitHub only lists PUBLIC repositories;
  # the scope is not widened for this. Up to MAX_PAGES pages of PER_PAGE (300 repositories) are read; a player with more sees the newest pushed 300. Never
  # raises: any answer GitHub will not give, on any page, is status :error with no repositories (never a half-list that a save could then be refused by).
  #
  #   status  :no_connection, :ok or :error
  #   names   ["owner/repo", ...] newest pushed first, only ones that can become a project's GitHub link
  ReposResult = Data.define(:status, :names) do
    def empty? = names.empty?
  end

  module Repos
    TTL = 1.minute
    PER_PAGE = 100
    MAX_PAGES = 3
    # The page render reads the list with tight timeouts (Github::Api `quick`); all its pages together get this long before it gives up.
    QUICK_BUDGET = 2.5

    module_function

    # `quick` is for the page render (the pop-up's list); the repository save asks with the normal timeouts.
    def for(user:, fresh: false, quick: false)
      return result(:no_connection) unless Config.enabled?

      connection = user.github_connection
      return result(:no_connection) if connection.nil? || connection.needs_reconnect?
      return ReposResult.new(status: :ok, names: usable(DevFake.repos)) if DevFake.active?(connection)

      key = "github-repos/#{user.id}/#{connection.updated_at.to_i}"
      Rails.cache.delete(key) if fresh
      Rails.cache.fetch(key, expires_in: TTL) { fetch(connection, quick: quick) }
    rescue StandardError
      result(:error)
    end

    # True when `name` ("owner/repo") is one of the player's listed repositories.
    def include?(user:, name:) = self.for(user: user).names.include?(name.to_s)

    def fetch(connection, quick: false)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + QUICK_BUDGET if quick
      names = []
      (1..MAX_PAGES).each do |page|
        return result(:error) if deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        query = { sort: "pushed", per_page: PER_PAGE, page: page }.to_query
        code, body = Api.get("/user/repos?#{query}", token: connection.access_token, user_agent: "battletown-repos", quick: quick)
        connection.mark_needs_reconnect! if code == 401
        return result(:error) unless code == 200

        rows = Array(JSON.parse(body.to_s))
        names.concat(rows.map { |row| row["full_name"] })
        break if rows.size < PER_PAGE
      end
      ReposResult.new(status: :ok, names: usable(names))
    rescue JSON::ParserError
      result(:error)
    end

    # Only names that Projects::RepoUrl accepts, so saving one can never fail the project's own check.
    def usable(names) = names.map(&:to_s).select { |name| Projects::RepoUrl.normalize("https://github.com/#{name}") }.uniq

    def result(status) = ReposResult.new(status: status, names: [])
  end
end
