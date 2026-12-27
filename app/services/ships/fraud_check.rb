module Ships
  # Fraudy's check (Fraudy::Client) for each of a ship's Hackatime projects, kept in Rails.cache (Solid Cache in production: durable and shared) and
  # shown as evidence under the review page's Hackatime check. It never answers the check for the reviewer: Fraudy says a high tier means unusual, not guilty.
  #
  # One entry per ship and project, keyed by a digest of the Hackatime id, the project name and the repository link (the reviewer's edit of the link
  # included), so an edited link is a new check. An entry is:
  #   pending     asked for, not answered; expires after PENDING_FOR, so a job lost to a restart is asked for again
  #   scored / no_heartbeats   Fraudy's answer, kept DONE_FOR
  #   error       kept ERROR_FOR so the next look retries, or DONE_FOR for the errors a retry cannot fix (PERMANENT)
  #
  #   request(ship)   marks what has no entry pending and enqueues FraudCheckJob once; fast, never raises
  #   run(ship)       the job's work: asks Fraudy for each pending or missing project, one at a time
  #   status(ship)    the rows for the page; reads only
  #
  # Never asks for a ship whose repository link is blank or not on GitHub. Inert (nothing cached, nothing enqueued, nothing asked) unless the flag `fraud_check` is on AND ENV["FRAUDY_TOKEN"] is set.
  module FraudCheck
    CACHE_VERSION = "v2".freeze
    PENDING_FOR = 15.minutes
    DONE_FOR = 12.hours
    ERROR_FOR = 2.minutes
    PERMANENT = %w[not_github repo_mismatch not_found too_much_history invalid_request].freeze
    TIERS = {
      "definitely" => [ "Definitely fraud", "destructive" ],
      "suspicious" => [ "Suspicious", "warning" ],
      "maybe" => [ "Maybe fraud", "info" ],
      "most_likely_not" => [ "Most likely not fraud", "success" ]
    }.freeze
    NO_REPO = "The code isn't on GitHub, so Fraudy can't check.".freeze
    NO_VERDICT = [ "No verdict", "muted" ].freeze

    module_function

    def enabled? = Features.enabled?(:fraud_check) && Fraudy.configured?

    def request(ship, force: false)
      return unless enabled?

      id = Telescreen.hackatime_id(ship.user)
      projects = projects_of(ship)
      return if id.nil? || projects.empty? || !github?(ship)

      marked = projects.select do |project|
        key = cache_key(ship, id, project)
        next false unless force || Rails.cache.read(key).nil?

        Rails.cache.write(key, { "state" => "pending" }, expires_in: PENDING_FOR)
        true
      end
      FraudCheckJob.perform_later(ship.id) if marked.any?
      nil
    rescue StandardError => error
      Rails.logger.warn("Ships::FraudCheck.request failed for ship #{ship.id} (#{error.class.name})")
      nil
    end

    # `lookup` is a callable (owner/repo) -> GitHub's own spelling or nil (Github::Repos.canonical_name); tests pass their own.
    def run(ship, client: Fraudy::Client, lookup: Github::Repos.method(:canonical_name))
      return unless enabled?

      id = Telescreen.hackatime_id(ship.user)
      return if id.nil? || !github?(ship)

      repo = nil
      projects_of(ship).each do |project|
        key = cache_key(ship, id, project)
        entry = Rails.cache.read(key)
        next unless entry.nil? || entry["state"] == "pending"

        repo ||= repo_to_send(ship, lookup)
        store(key, ask(client, id, project, repo))
      end
      nil
    end

    # Fraudy compares the repository case-sensitively and Battletown stores links lowercased, so it is sent GitHub's own spelling when GitHub gives it,
    # and the stored link otherwise. Only here, in the job: never in a web request.
    def repo_to_send(ship, lookup)
      stored = ship.snapshot_value(:repo_url)
      path = Projects::RepoUrl.normalize(stored).to_s.delete_prefix("https://github.com/")
      name = lookup.call(path)
      name.present? && name.downcase == path ? "https://github.com/#{name}" : stored
    rescue StandardError
      stored
    end

    # One row per project for the review page. States: pending, scored, no_heartbeats, error, none (nothing cached yet),
    # unavailable (no usable Hackatime id) and no_repo (the code is not on GitHub).
    def status(ship)
      id = Telescreen.hackatime_id(ship.user)
      projects_of(ship).map do |project|
        if id.nil? then { project: project, state: "unavailable" }
        elsif !github?(ship) then { project: project, state: "no_repo", message: NO_REPO }
        else row(project, id, Rails.cache.read(cache_key(ship, id, project)))
        end
      end
    end

    # Fraudy only checks GitHub repositories (and requires the link): decided at read time, nothing cached.
    def github?(ship) = Projects::RepoUrl.github?(ship.snapshot_value(:repo_url))

    def projects_of(ship) = Array(ship.hackatime_projects).map { |name| name.to_s.strip }.compact_blank.uniq

    def ask(client, id, project, repo)
      client.check_fraud(hackatime_id: id, project: project, github_repo: repo)
    rescue StandardError
      Fraudy::Result.error("unavailable", Fraudy::Client::BUSY)
    end

    def store(key, result)
      ttl = result.error? && !PERMANENT.include?(result.code) ? ERROR_FOR : DONE_FOR
      Rails.cache.write(key, result.to_cache, expires_in: ttl)
    rescue StandardError => error
      Rails.logger.warn("Ships::FraudCheck could not keep a result (#{error.class.name})")
    end

    def row(project, id, entry)
      base = { project: project, url: Fraudy.url_for(id, project) }
      return base.merge(state: "none") unless entry.is_a?(Hash)
      return base.merge(state: "pending") if entry["state"] == "pending"

      result = Fraudy::Result.from_cache(entry)
      return base.merge(state: "none") unless result

      case result.state
      when "error" then base.merge(state: "error", code: result.code, message: result.message)
      when "no_heartbeats" then base.merge(state: "no_heartbeats")
      else
        label, variant = TIERS.fetch(result.prediction, NO_VERDICT)
        base.merge(state: "scored", prediction: result.prediction, label: label, variant: variant,
                   human_seconds: result.human_seconds, ai_seconds: result.ai_seconds, recommended_total_seconds: result.recommended_total_seconds,
                   recommended_deflation_seconds: result.recommended_deflation_seconds,
                   human_text: hours(result.human_seconds), ai_text: hours(result.ai_seconds), total_text: hours(result.recommended_total_seconds),
                   human_short: short_hours(result.human_seconds), ai_short: short_hours(result.ai_seconds), total_short: short_hours(result.recommended_total_seconds))
      end
    rescue StandardError
      base.merge(state: "none")
    end

    # The way the rest of the review page reads hours ("8.7 h").
    def hours(seconds) = seconds.nil? ? nil : "#{Ships::Limits.format(seconds)} h"

    # The figures in a project's pill: "4h", "1.5h", "4.33h" (two decimals at most, no trailing zero, no space), nil when Fraudy gave none.
    def short_hours(seconds) = seconds.nil? ? nil : "#{ActiveSupport::NumberHelper.number_to_rounded(seconds / 3600.0, precision: 2, strip_insignificant_zeros: true)}h"

    def cache_key(ship, id, project)
      digest = Digest::SHA256.hexdigest([ id, project, ship.snapshot_value(:repo_url) ].to_json).first(16)
      "ship_fraud_check/#{CACHE_VERSION}/ship-#{ship.id}/#{digest}"
    end
  end
end
