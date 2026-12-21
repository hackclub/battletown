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

  # One pasted repository link, looked up on its own (Repos.public_repo): a public repository that GitHub leaves out of /user/repos, such as one an
  # organisation owns, can still be linked.
  #
  #   status  :ok, :not_found (private, misspelt or gone), :busy (GitHub gave no usable answer) or :no_connection
  #   name    the repository's own spelling ("Octo/Cat") when :ok, otherwise nil
  PublicRepoResult = Data.define(:status, :name)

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

    # Asks GitHub (GET /repos/{owner}/{repo}) with the player's own token, not the shared one, whether `name` ("owner/repo") is a public repository. Only an
    # :ok or :not_found answer is cached for the minute: a :busy one is worth asking again at once. Never raises.
    def public_repo(user:, name:)
      return PublicRepoResult.new(status: :no_connection, name: nil) unless Config.enabled?

      connection = user.github_connection
      return PublicRepoResult.new(status: :no_connection, name: nil) if connection.nil? || connection.needs_reconnect?

      name = usable([ name ]).first
      return PublicRepoResult.new(status: :not_found, name: nil) if name.nil?
      return PublicRepoResult.new(status: :ok, name: name) if DevFake.active?(connection)

      key = "github-public-repo/#{user.id}/#{connection.updated_at.to_i}/#{name.downcase}"
      Rails.cache.read(key) || lookup(connection, name).tap { |found| Rails.cache.write(key, found, expires_in: TTL) unless found.status == :busy }
    rescue StandardError
      PublicRepoResult.new(status: :busy, name: nil)
    end

    CANONICAL_FOUND_FOR = 1.day

    # GitHub's own spelling ("Octo/Cat") of a public repository ("octo/cat", any case), or nil. Battletown stores links lowercased, but a service that
    # compares case-sensitively (Fraudy) needs the real one. Asks GET /repos/{owner}/{repo} with the shared token (no player's). Only a 200 whose full_name
    # is the same repository apart from case counts: a 404, a 301 (renamed or moved), a used-up rate limit, a bad body or a different repository is nil.
    # A found name is kept a day; nil is never kept, so the next ask tries again. `http` is a callable (path) -> [status, body], for tests. Never raises.
    def canonical_name(name, http: Api.method(:get))
      path = name.to_s.strip.delete_prefix("https://github.com/").delete_prefix("http://github.com/").delete_suffix("/")
      return unless usable([ path ]).any? && path.count("/") == 1

      key = "github-canonical-name/v1/#{path.downcase}"
      cached = Rails.cache.read(key)
      return cached if cached

      code, body = http.call("/repos/#{path}", user_agent: "battletown-repos")
      return unless code == 200

      full_name = JSON.parse(body.to_s)["full_name"]
      return unless full_name.is_a?(String) && full_name.downcase == path.downcase && usable([ full_name ]).any?

      Rails.cache.write(key, full_name, expires_in: CANONICAL_FOUND_FOR)
      full_name
    rescue StandardError
      nil
    end

    def lookup(connection, name)
      code, body = Api.get("/repos/#{name}", token: connection.access_token, user_agent: "battletown-repos")
      connection.mark_needs_reconnect! if code == 401
      return PublicRepoResult.new(status: :no_connection, name: nil) if code == 401
      return PublicRepoResult.new(status: :not_found, name: nil) if [ 301, 403, 404, 410, 451 ].include?(code)
      return PublicRepoResult.new(status: :busy, name: nil) unless code == 200

      row = JSON.parse(body.to_s)
      return PublicRepoResult.new(status: :not_found, name: nil) unless row.is_a?(Hash) && row["private"] == false

      full_name = usable([ row["full_name"] ]).first
      full_name ? PublicRepoResult.new(status: :ok, name: full_name) : PublicRepoResult.new(status: :busy, name: nil)
    rescue JSON::ParserError
      PublicRepoResult.new(status: :busy, name: nil)
    end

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
