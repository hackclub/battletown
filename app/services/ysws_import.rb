# People who shipped in another Hack Club YSWS (Crescent, Terra) and keep building in Battletown.
#
#   YswsImport::Matcher.call(user)          # at sign-in: finds their approved ships by Hack Club email (in the local YswsShip copy) and stores them (ImportedShip)
#   YswsImport::Sync.call                   # the background copy of the program's ships from Airtable, about hourly (the only Airtable reader)
#   YswsImport::Importer.attach!(user:, program:, ships:)   # the same, for staff attaching by hand
#   YswsImport::Choice.for(user)            # where the person stands: nothing to offer, a pick to make, or a project already picked
#   YswsImport::Bonus.credit!(user)         # the one-time coins, when the import path's onboarding finishes
#   YswsImport::Milestone                   # Terra's 15 coins at 10 approved hours here, for people on Terra's own list (YswsParticipant)
#
# Everything about a program (its Airtable program name, its bonus) comes from config/game.yml under the program's own key, so another
# program is one more key there and one more entry in PROGRAMS (and its routes, which are generated from PROGRAMS). The lookup source is swappable (YswsImport.source=): the real one reads the
# Unified YSWS base, the fake one lets the whole flow be clicked with no token (development) or tested (YswsImport::Fake.directory=).
module YswsImport
  PROGRAMS = %w[crescent terra].freeze
  # The programs whose team sends a list of who really took part (YswsParticipant, loaded at /admin/<key>). Crescent has none, and gains nothing from this.
  PARTICIPANT_PROGRAMS = %w[terra].freeze
  LOGO_SIZES = { "crescent" => [ 1024, 505 ], "terra" => [ 1024, 524 ] }.freeze # app/assets/images/ysws/<key>-logo.webp

  # A program that is dark until its flag is on (Features). Terra's whole player-facing path is behind `terra_path`; Crescent has no gate.
  GATES = { "terra" => :terra_path }.freeze

  Program = Data.define(:key, :ysws_name, :bonus_coins) do
    # The program a PLAYER may meet: nil for an unknown key, and for a gated program while its flag is off. Every player path (landing, screens, sign-in match,
    # dashboard card, offers) asks this or `all`, so a dark program simply is not there. Staff pages, the sync and the rake tasks use `lookup` and `every`.
    def self.find(key) = YswsImport.live?(key) ? lookup(key) : nil

    # The program whatever its flag says (staff pages, the background copy of its ships, an imported ship's own program).
    def self.lookup(key)
      return unless PROGRAMS.include?(key.to_s)

      raw = Rails.application.config_for(:game).fetch(key.to_sym)
      new(key: key.to_s, ysws_name: raw.fetch(:ysws_name), bonus_coins: Integer(raw.fetch(:import_bonus_coins)))
    end

    def self.all = PROGRAMS.filter_map { |key| find(key) }

    def self.every = PROGRAMS.filter_map { |key| lookup(key) }

    # The coin ledger key: once per person, ever.
    def bonus_key(user) = "ysws_import:#{key}:#{user.id}"

    def fallback_title = "#{ysws_name} project"

    # The program's own logo files (app/assets/images/ysws), or nil when none was supplied: the pages then say the name in words.
    def logo(small: false)
      name = "ysws/#{key}-logo#{'-small' if small}.webp"
      name if Rails.root.join("app/assets/images", name).exist?
    end

    # The pixel size of the large logo file, for the img tag (each program's art has its own proportions).
    def logo_size = LOGO_SIZES.fetch(key)

    # The landing's line before "Keep building here." Crescent is closing; Terra's wording does not claim that.
    def landing_tagline = key == "crescent" ? "Crescent is ending." : "Shipped to #{ysws_name}?"

    # The tags of the program's announcement link (its landing page is /<key>): see Analytics::RequestInfo.
    def link_tags = { utm_source: key, utm_medium: "slack", utm_campaign: "#{key}_continuation" }

    # The "sync" job's name in JobRun and cron (config/job_schedule.yml, lib/tasks/ysws_import.rake).
    def sync_job = "#{key}:sync"
  end

  # One approved project as the source reports it (no person data beyond what the page shows).
  Ship = Data.define(:record_id, :title, :description, :code_url, :playable_url, :screenshot_url, :approved_on, :hours)

  class << self
    attr_writer :source

    # Whether players may meet this program now: always for one with no gate (Crescent), and for a gated one (Terra) only while its flag is on.
    def live?(key)
      return false unless PROGRAMS.include?(key.to_s)

      gate = GATES[key.to_s]
      gate.nil? || Features.enabled?(gate)
    end

    # What every web request asks: the local copy of the program's ships (YswsShip, kept by YswsImport::Sync), never Airtable. In development
    # without a token, and in tests, the fake one, which finds nothing outside development.
    def source
      @source ||= real? ? Source::Local.new : Fake.new
    end

    # The Airtable source the background sync reads (Sync only; no request ever uses it).
    def remote
      @remote ||= Source::Airtable.new
    end

    def real? = !Rails.env.test? && (Rails.env.production? || Airtable::Client.token?)

    def reset!
      @source = @remote = nil
    end
  end
end
