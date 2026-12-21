module Ships
  # Whose repository this is, for the admin MCP's get_ship: the owner and name in the link, the player's own GitHub login (their GithubConnection), whether
  # the owner is the player, and how many of the repository's commits are the player's and how many are anyone else's, in the ship's window and over
  # the repository's whole life. A pre-review reads this instead of assuming a repository is the player's: a link to someone else's project (the player's
  # time and commits are then in a repository they do not own) must be obvious here. Same GitHub client, timeouts and ten-minute cache as the other GitHub reads.
  # Never raises; what GitHub would not say is nil and `notes` says so. Counts of 100 are a floor ("100 or more": GitHub's page size).
  #
  #   repo_owner, repo_name   from the link (nil when it is not a GitHub link)
  #   player_login            the player's linked GitHub login, nil when they have not linked one
  #   owner_is_player         true / false, nil when it cannot be told (no login or not a GitHub link)
  #   window                  { player_commits:, all_commits:, other_commits: } inside the ship's window (the player's from RepoActivity's author-filtered list)
  #   overall                 { player_commits:, total_commits:, other_commits:, contributors: [{ login, commits }] } from GitHub's contributor list (top 10)
  #   notes                   plain sentences: the owner is not the player, the player has no commits here, what was not available
  module RepoOwnership
    TTL = 10.minutes
    PAGE = 100

    module_function

    def call(ship, activity, http: Github::Api.method(:get))
      login = ship.user.github_connection&.login.presence
      Rails.cache.fetch("ship-repo-ownership/#{ship.id}/#{ship.repo_url}/#{login}/#{Array(activity[:commits]).size}", expires_in: TTL) { build(ship, activity, login, http) }
    end

    def build(ship, activity, login, http)
      match = Projects::RepoUrl::PATTERN.match(Projects::RepoUrl.normalize(ship.repo_url).to_s)
      return { repo_owner: nil, repo_name: nil, player_login: login, owner_is_player: nil, window: nil, overall: nil, notes: [ "The repository is not on GitHub, so ownership and authorship were not checked." ] } unless match

      notes = []
      owner = match[:owner]
      owner_is_player = login ? owner.casecmp?(login) : nil
      notes << "The player has not linked a GitHub account, so who owns the repository and who wrote the commits cannot be matched to them." if login.nil?
      notes << "The repository belongs to #{owner}, not to the player (#{login})." if owner_is_player == false
      path = "/repos/#{owner}/#{match[:repo]}"
      window = window_counts(ship, activity, path, http, login, notes)
      overall = overall_counts(path, http, login, notes)
      notes << "The player has no commits in this repository's contributor list." if overall && login && overall[:player_commits].zero? && overall[:contributors].any?
      { repo_owner: owner, repo_name: match[:repo], player_login: login, owner_is_player: owner_is_player, window: window, overall: overall, notes: notes }
    end

    def window_counts(ship, activity, path, http, login, notes)
      return nil unless activity[:repo] == "public"

      from = Time.zone.at(activity[:from].to_f).utc.iso8601
      to = Time.zone.at(activity[:to].to_f).utc.iso8601
      code, body = http.call("#{path}/commits?#{{ per_page: PAGE, since: from, until: to }.to_query}")
      unless code == 200
        notes << "GitHub would not list the repository's commits in the window."
        return nil
      end
      all = Array(JSON.parse(body.to_s)).size
      player = login && activity[:source] == "github" && !activity[:all_authors] ? Array(activity[:commits]).size : nil
      notes << "The window's commits are not matched to the player (no linked GitHub account, or they chose not to use GitHub)." if player.nil?
      { player_commits: player, all_commits: all, other_commits: (all - player if player && all >= player) }
    rescue JSON::ParserError
      nil
    end

    def overall_counts(path, http, login, notes)
      code, body = http.call("#{path}/contributors?per_page=#{PAGE}")
      unless code == 200
        notes << "GitHub would not list the repository's contributors (an empty repository, or no answer)."
        return nil
      end
      rows = Array(JSON.parse(body.to_s)).map { { login: it["login"].to_s, commits: it["contributions"].to_i } }
      total = rows.sum { it[:commits] }
      mine = login ? rows.find { it[:login].casecmp?(login) }&.fetch(:commits) || 0 : nil
      { player_commits: mine, total_commits: total, other_commits: (total - mine if mine), contributors: rows.first(10) }
    rescue JSON::ParserError
      nil
    end
  end
end
