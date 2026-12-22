module Ships
  module Warnings
    # The pre-ship warnings as the SCREENS use them (flag `preship_warnings`): the detectors of Ships::Warnings, asked about a project's CURRENT window (nothing is submitted yet),
    # remembered so a page that renders often never asks GitHub, Hackatime or Airtable on every render, and with the two that BLOCK a ship named here.
    #
    #   Live.call(project, only: %w[readme_content], ...)   -> { "readme_content" => Result }   asked now when not remembered (a ship form: the player is working on this page)
    #   Live.call(project, only: %w[commit_cadence ai_share], wait: false)   -> the same Hash, with only what is remembered; the rest is asked in the background
    #                                                          (Ships::WarmWarningsJob) and shows up on a later render. The dashboard uses this: a page must never wait on GitHub.
    #   Live.refusals(project, ...)                          -> the blocking Results to refuse a submit with, asked FRESH (never remembered), from the links the form is sending
    #
    # Remembered for TTL by what the answer depends on (the project, the two links, the linked Hackatime names): ten minutes for a clean answer like the link checks, two for a warning
    # (so a fixed README is seen soon), one for an unchecked one. Every failure is :unchecked, and :unchecked never warns and never blocks.
    #
    # BLOCKING: repo_no_project_files (the repository holds only a zip or notes) and double_dip (another program already counted this time, with CURRENT evidence: see
    # DoubleDip). A block needs a definite :warn. Nothing that could not be asked ever blocks.
    module Live
      TTL = { ok: 10.minutes, warn: 2.minutes, unchecked: 1.minute }.freeze
      BLOCKING = %w[repo_no_project_files double_dip].freeze
      # The dashboard's AI badge is softer than the warning (AiShare warns from 30%): it shows from this share of the window as AI coding.
      BADGE_SHARE = 0.25
      VERSION = "v1".freeze

      class << self
        # Tests and local previews only: callables that stand in for the network. Nil in production.
        attr_accessor :http, :double_claim, :cupid
      end

      module_function

      # Every pre-ship warning (flag `preship_warnings`): the commit nudge, the AI badge, the ship-form notes and the two blocks.
      def enabled?(user = nil) = Features.enabled?(:preship_warnings, user)

      # Only the dashboard's AI badge and its card (flag `preship_ai_warning`, or the full flag, which includes it). It asks one detector, ai_share, and can never refuse a ship.
      def ai_enabled?(user = nil) = enabled?(user) || Features.enabled?(:preship_ai_warning, user)

      # The dashboard warnings this player may be asked about: commit_cadence needs the full flag, ai_share either flag.
      def dashboard_keys(user = nil)
        return %w[commit_cadence ai_share] if enabled?(user)

        ai_enabled?(user) ? %w[ai_share] : []
      end

      # { key => Result } for the keys in `only`. `fresh` skips what is remembered (the answer is still remembered, so the page that follows agrees). `wait: false` never asks: what is not remembered comes back
      # :unchecked ("warming") and is asked by a background job. `repo_url`, `demo_url` and `names` replace the project's own (a form being sent says what it holds now).
      def call(project, only:, wait: true, fresh: false, repo_url: nil, demo_url: nil, names: nil, as_of: Time.current)
        keys = Array(only).map(&:to_s)
        inputs = inputs_for(project, repo_url: repo_url, demo_url: demo_url, names: names)
        results = {}
        keys.each { |key| (hit = (read(project, key, inputs) unless fresh)) && results[key] = hit }
        missing = keys - results.keys
        return results if missing.empty?

        unless wait
          warm_later(project, missing)
          return results.merge(missing.to_h { |key| [ key, Warnings.unchecked(key, "warming") ] })
        end

        asked = ask(project, missing, inputs, as_of)
        asked.each { |key, result| write(project, key, inputs, result) } # a fresh ask is remembered too, so the page that follows agrees with it
        results.merge(asked)
      end

      # What an answer depends on (and so what it is remembered by): the two links and the linked Hackatime names, the project's own unless the caller says what a form holds now.
      def inputs_for(project, repo_url: nil, demo_url: nil, names: nil)
        { repo_url: (repo_url || project.repo_url).to_s.strip, demo_url: (demo_url || project.demo_url).to_s.strip,
          names: Array(names || project.hackatime_links.pluck(:hackatime_project)).map(&:to_s).sort }
      end

      # The blocking results to refuse a submit with: the ones that warn with CURRENT evidence, asked fresh.
      def refusals(project, repo_url: nil, demo_url: nil, names: nil)
        found = call(project, only: BLOCKING, fresh: true, repo_url: repo_url, demo_url: demo_url, names: names)
        found.values.select { |result| blocking?(result) }
      end

      def blocking?(result) = BLOCKING.include?(result.key) && result.warn? && (result.key != "double_dip" || result.facts[:current] == true)

      # Whether an ai_share result earns the dashboard's badge: the detector's own warning, or a Hackatime share from BADGE_SHARE.
      def ai_badge?(result) = result.key == "ai_share" && (result.warn? || result.facts[:hackatime_share].to_f >= BADGE_SHARE)

      # The `ask` below, for the background job.
      def warm(project, keys) = call(project, only: keys)

      def ask(project, keys, inputs, as_of)
        window = Ships::Window.call(project)
        return keys.to_h { |key| [ key, Warnings.unchecked(key, "nothing coded yet") ] } if window.empty? || window.start_date.nil?

        ship = Ship.new(user_id: project.user_id, project_id: project.id, repo_url: inputs[:repo_url], demo_url: inputs[:demo_url], coded_seconds: window.seconds,
                        window_start_date: window.start_date, window_end_date: window.end_date, daily_seconds: window.seconds_by_date.transform_keys(&:to_s),
                        hackatime_projects: inputs[:names].presence || window.hackatime_projects)
        # Hackatime is asked for its AI figure (three requests) only when that is the question.
        options = { ai_seconds: (keys.include?("ai_share") ? :ship : nil) }
        options[:http] = http if http
        options[:double_claim] = double_claim || -> { UnifiedYsws::DoubleClaim.check(ship, force: true) }
        options[:cupid] = cupid if cupid
        context = Context.from_ship(ship, as_of: as_of, **options)
        Warnings.call(context, only: keys).index_by(&:key)
      rescue StandardError => error
        Rails.logger.warn("[Ships::Warnings::Live] #{error.class}")
        keys.to_h { |key| [ key, Warnings.unchecked(key, "error") ] }
      end

      def cache_key(project, key, inputs) = "preship/#{VERSION}/#{project.id}/#{key}/#{Digest::SHA256.hexdigest(inputs.to_json).first(16)}"

      def read(project, key, inputs)
        stored = Rails.cache.read(cache_key(project, key, inputs))
        Result.new(key: stored[0], status: stored[1], facts: stored[2]) if stored.is_a?(Array) && stored.size == 3
      end

      def write(project, key, inputs, result)
        Rails.cache.write(cache_key(project, key, inputs), [ result.key, result.status, result.facts ], expires_in: TTL.fetch(result.status))
      end

      # One background ask per project a minute, however often the dashboard renders.
      def warm_later(project, keys)
        return unless Rails.cache.write("preship/warming/#{project.id}", true, unless_exist: true, expires_in: 1.minute)

        Ships::WarmWarningsJob.perform_later(project.id, keys)
      end
    end
  end
end
