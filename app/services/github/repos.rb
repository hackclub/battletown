module Github
  # The repositories the player can pick for their project in the commit pop-up: their own GitHub repositories, newest pushed first, found through their
  # GitHub connection (their token) and cached for a minute like Github::Commits. The OAuth scope is read:user, so GitHub only lists PUBLIC repositories;
  # the scope is not widened for this. Never raises: any answer GitHub will not give is status :error with no repositories.
  #
  #   status  :no_connection, :ok or :error
  #   names   ["owner/repo", ...] newest pushed first, only ones that can become a project's GitHub link
  ReposResult = Data.define(:status, :names) do
    def empty? = names.empty?
  end

  module Repos
    TTL = 1.minute
    PER_PAGE = 100

    module_function

    def for(user:, fresh: false)
      return result(:no_connection) unless Config.enabled?

      connection = user.github_connection
      return result(:no_connection) if connection.nil? || connection.needs_reconnect?
      return ReposResult.new(status: :ok, names: usable(DevFake.repos)) if DevFake.active?(connection)

      key = "github-repos/#{user.id}/#{connection.updated_at.to_i}"
      Rails.cache.delete(key) if fresh
      Rails.cache.fetch(key, expires_in: TTL) { fetch(connection) }
    rescue StandardError
      result(:error)
    end

    # True when `name` ("owner/repo") is one of the player's listed repositories.
    def include?(user:, name:) = self.for(user: user).names.include?(name.to_s)

    def fetch(connection)
      code, body = Api.get("/user/repos?#{{ sort: 'pushed', per_page: PER_PAGE }.to_query}", token: connection.access_token, user_agent: "battletown-repos")
      connection.mark_needs_reconnect! if code == 401
      return result(:error) unless code == 200

      ReposResult.new(status: :ok, names: usable(Array(JSON.parse(body.to_s)).map { |row| row["full_name"] }))
    rescue JSON::ParserError
      result(:error)
    end

    # Only names that Projects::RepoUrl accepts, so saving one can never fail the project's own check.
    def usable(names) = names.map(&:to_s).select { |name| Projects::RepoUrl.normalize("https://github.com/#{name}") }.uniq

    def result(status) = ReposResult.new(status: status, names: [])
  end
end
