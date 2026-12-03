# People who shipped in another Hack Club YSWS (Crescent first, Terra later) and keep building in Battletown.
#
#   YswsImport::Matcher.call(user)          # at sign-in: finds their approved ships by Hack Club email and stores them (ImportedShip)
#   YswsImport::Importer.attach!(user:, program:, ships:)   # the same, for staff attaching by hand
#   YswsImport::Choice.for(user)            # where the person stands: nothing to offer, a pick to make, or a project already picked
#   YswsImport::Bonus.credit!(user)         # the one-time coins, when the import path's onboarding finishes
#
# Everything about a program (its Airtable program name, its bonus) comes from config/game.yml under the program's own key, so a second
# program is one more key there and one more entry in PROGRAMS. The lookup source is swappable (YswsImport.source=): the real one reads the
# Unified YSWS base, the fake one lets the whole flow be clicked with no token (development) or tested (YswsImport::Fake.directory=).
module YswsImport
  PROGRAMS = %w[crescent].freeze

  Program = Data.define(:key, :ysws_name, :bonus_coins) do
    def self.find(key)
      return unless PROGRAMS.include?(key.to_s)

      raw = Rails.application.config_for(:game).fetch(key.to_sym)
      new(key: key.to_s, ysws_name: raw.fetch(:ysws_name), bonus_coins: Integer(raw.fetch(:import_bonus_coins)))
    end

    def self.all = PROGRAMS.filter_map { |key| find(key) }

    # The coin ledger key: once per person, ever.
    def bonus_key(user) = "ysws_import:#{key}:#{user.id}"

    def fallback_title = "#{ysws_name} project"
  end

  # One approved project as the source reports it (no person data beyond what the page shows).
  Ship = Data.define(:record_id, :title, :description, :code_url, :playable_url, :screenshot_url, :approved_on, :hours)

  class << self
    attr_writer :source

    # The Airtable lookup when a token exists (or in production, where no token fails closed: every lookup raises Airtable::Error::NoToken, which the
    # matcher treats as "nothing found"); otherwise the fake one, which finds nothing outside development.
    def source
      @source ||= (!Rails.env.test? && (Rails.env.production? || Airtable::Client.token?)) ? Source::Airtable.new : Fake.new
    end

    def reset! = @source = nil
  end
end
