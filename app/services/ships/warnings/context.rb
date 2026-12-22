module Ships
  module Warnings
    # What the detectors read about one ship at one moment: the numbers the ship holds (window, daily seconds, Hackatime AI seconds), its two links, and a
    # `source` that answers questions about the repository (GithubSource, CodebergSource, or a fake in tests). Everything slow is asked lazily and once.
    #
    # `repo_for` is a callable (owner, name) -> a GithubSource, for a release link on a repository other than the ship's own.
    # `double_claim` is a callable returning a UnifiedYsws::DoubleClaim::Verdict (or nil) and `cupid` one returning a Hash from Cupid's API (or nil); both are
    # injected so detectors never touch the network in tests.
    Context = Data.define(:ship_id, :coded_seconds, :daily_seconds, :time_zone, :window_from, :as_of, :ai_seconds, :repo_url, :demo_url, :source, :repo_for, :double_claim, :cupid) do
      def hours = coded_seconds.to_f / 3600

      # [date, seconds] pairs for days with coding, oldest first.
      def days = daily_seconds.map { |date, seconds| [ Date.parse(date.to_s), seconds.to_i ] }.select { |_, seconds| seconds.positive? }.sort

      def zone = ActiveSupport::TimeZone[time_zone.to_s] || ActiveSupport::TimeZone["UTC"]

      # The local date a moment falls on, in the player's own time zone.
      def local_date(time) = time.in_time_zone(zone).to_date

      # The first moment of the window: the start of the first day with coding.
      def window_start
        first = days.first&.first
        zone.local(first.year, first.month, first.day).beginning_of_day if first
      end

      # A draft has no stored Hackatime AI figure (AiCoding.fetch! fills it once sent): ask Hackatime now. nil when it cannot be asked.
      def self.live_ai_seconds(ship)
        return unless ship.status_draft?

        figures = Ships::AiCoding.live_figures(ship, art: false)
        figures == :none ? 0 : figures&.first
      rescue StandardError
        nil
      end

      # `as_of`: now before Send, a ship's submitted_at when backtesting. Reads the ship's own figures; the repository is asked through `source`.
      def self.from_ship(ship, as_of: Time.current, http: Github::Api.method(:get), gitea_http: nil, ai_seconds: :ship, cupid: nil, double_claim: nil)
        zone = ActiveSupport::TimeZone[ship.user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
        from = zone.local(ship.window_start_date.year, ship.window_start_date.month, ship.window_start_date.day).beginning_of_day
        daily = ship.daily_seconds.presence || {}
        # The repository is read as it stood at `as_of` (the moment the ship was, or is about to be, sent), not at the end of the window: players commit after the
        # last coded day, and the reviewer sees the repository as of the Send.
        to = as_of
        ai = ai_seconds == :ship ? (ship.ai_coding_seconds || live_ai_seconds(ship)) : ai_seconds
        new(ship_id: ship.id, coded_seconds: ship.coded_seconds, daily_seconds: daily, time_zone: ship.user.time_zone, window_from: from, as_of: to,
            ai_seconds: ai, repo_url: ship.repo_url, demo_url: ship.demo_url, source: RepoSource.for(ship.repo_url, window_from: from, as_of: to, http: http, gitea_http: gitea_http),
            repo_for: ->(owner, name) { GithubSource.new(owner: owner, name: name, window_from: from, as_of: to, http: http) },
            double_claim: double_claim || -> { UnifiedYsws::DoubleClaim.check(ship) }, cupid: cupid || -> { Cupid.lookup(ship.demo_url, ship.repo_url) })
      end
    end
  end
end
