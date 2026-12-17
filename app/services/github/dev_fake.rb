require "json"

module Github
  # Development only, and only with no GitHub OAuth app: a fake GitHub. "Connect GitHub" connects at once (GithubConnectionsController#fake) and the
  # commits come from a small file per player (tmp/dev_fake_commits/<user id>.json) that the commit pop-up's development button adds to. Every entry
  # point checks Config.dev_fake?, so in production and test the fake token is just a token GitHub would refuse.
  module DevFake
    TOKEN = "dev-fake-github-token".freeze
    LOGIN = "dev-user".freeze
    TEAMMATE = "dev-teammate".freeze

    module_function

    def token?(token) = token == TOKEN

    def active?(connection) = Config.dev_fake? && connection&.access_token == TOKEN

    def connect!(user)
      return unless Config.dev_fake?

      connection = GithubConnection.find_or_initialize_by(user_id: user.id)
      connection.update!(github_uid: "88#{user.id}", login: LOGIN, access_token: TOKEN, scopes: GithubConnection::SCOPE, connected_at: Time.current, needs_reconnect: false)
      connection
    end

    # [{ message:, at: epoch seconds, author: login }] this player's fake commits, oldest first. Some are by a teammate: Commits keeps only the connection's login.
    def commits(user)
      JSON.parse(File.read(path(user))).map { |row| { message: row["message"].to_s, at: row["at"].to_f, author: row["author"].presence || LOGIN } }
    rescue Errno::ENOENT, JSON::ParserError
      []
    end

    # A few repositories for the pick-your-repo step, newest pushed first (what GitHub's /user/repos?sort=pushed gives).
    def repos = %w[dev-user/space-farm dev-user/battle-notes dev-user/dotfiles dev-user/pixel-pals]

    def add_commit!(user, at: Time.current)
      list = commits(user)
      list << { message: "Fake commit by a teammate", at: at.to_f - 60, author: TEAMMATE }
      list << { message: "Fake commit #{list.size / 2 + 1}", at: at.to_f, author: LOGIN }
      FileUtils.mkdir_p(File.dirname(path(user)))
      File.write(path(user), JSON.generate(list))
    end

    def reset!(user) = FileUtils.rm_f(path(user))

    def path(user) = Rails.root.join("tmp", "dev_fake_commits", "#{user.id}.json")
  end
end
