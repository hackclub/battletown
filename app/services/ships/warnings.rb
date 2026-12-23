module Ships
  # Warnings that tell a player about faults BEFORE they press Ship, built from what reviewers sent ships back for (2026-12-08 to 12-21, see
  # `rake ships:backtest_warnings`, which runs every detector over every decided ship as it was when submitted and prints how many sent-back ships each one
  # catches and how many approved ships it wrongly flags). Plain services, no UI: each detector returns a Result any screen can show.
  #
  #   key      commit_cadence, ai_share, readme_content, playable_not_build, repo_no_project_files or double_dip
  #   status   :ok (looked and found nothing), :warn (looked and found the fault) or :unchecked (could not look: GitHub or Hackatime would not answer, the
  #            repository is on a host we cannot read, or the field was not filled in yet). :unchecked never means a fault.
  #   facts    a small Hash of what was seen (numbers, kinds, names of files), enough for a screen to say what to fix. Never a player's name or email.
  #
  # Never raises. Guidance only: nothing here refuses a ship.
  module Warnings
    Result = Data.define(:key, :status, :facts) do
      def warn? = status == :warn
      def ok? = status == :ok
      def unchecked? = status == :unchecked
      def as_json(*) = { key: key, status: status, facts: facts }
    end

    DETECTORS = {
      "commit_cadence" => -> { CommitCadence },
      "ai_share" => -> { AiShare },
      "readme_content" => -> { ReadmeContent },
      "playable_not_build" => -> { PlayableNotBuild },
      "repo_no_project_files" => -> { RepoNoProjectFiles },
      "double_dip" => -> { DoubleDip }
    }.freeze

    module_function

    def keys = DETECTORS.keys

    # Every detector for a draft or submitted ship, as it is `as_of` (now before Send; a ship's submitted_at when backtesting). `context` can be built by hand.
    def call(ship_or_context, as_of: Time.current, only: nil, **options)
      context = ship_or_context.is_a?(Context) ? ship_or_context : Context.from_ship(ship_or_context, as_of: as_of, **options)
      (only ? Array(only).map(&:to_s) : keys).map { |key| run(key, context) }
    end

    def run(key, context)
      DETECTORS.fetch(key.to_s).call.call(context)
    rescue StandardError => error
      Rails.logger.warn("[Ships::Warnings] #{key} failed: #{error.class}")
      Result.new(key: key.to_s, status: :unchecked, facts: { reason: "error" })
    end

    def ok(key, facts = {}) = Result.new(key: key, status: :ok, facts: facts)
    def warn(key, facts = {}) = Result.new(key: key, status: :warn, facts: facts)
    def unchecked(key, reason, facts = {}) = Result.new(key: key, status: :unchecked, facts: facts.merge(reason: reason))
  end
end
