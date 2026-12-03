module YswsImport
  # At sign-in: looks the person's Hack Club email up in each program's approved ships and stores what it finds (Importer). Only for someone who
  # has not finished onboarding, and only once per program (a person who already has ships for it is not looked up again). Never raises and never
  # holds a sign-in up for long: any failure (no token, Airtable down, a bad answer) is logged as a class name and means "nothing found", so they
  # get the normal onboarding.
  module Matcher
    module_function

    # True when the person now has ships to choose from.
    def call(user, source: YswsImport.source)
      return check_existing_player(user, source) if user.onboarded?
      return false if user.email.blank?

      Program.all.each do |program|
        next if user.imported_ships.for_program(program.key).exists?

        ships = source.ships_for(user.email, program: program)
        Importer.attach!(user: user, program: program, ships: ships, source: source) if ships.any?
      end
      Choice.for(user).present?
    rescue StandardError => error
      Rails.logger.warn("YswsImport lookup failed: #{error.class.name}")
      false
    end

    # Someone who finished onboarding before the program's import existed: looked up once (the column says it worked), their ships stored
    # but not made into projects; YswsImport::Offer shows them the card. Always false: this is not the onboarding choice.
    def check_existing_player(user, source)
      return false if user.email.blank? || user.ysws_import_checked_at.present?

      Program.all.each do |program|
        next if user.imported_ships.for_program(program.key).exists?

        ships = source.ships_for(user.email, program: program)
        Importer.attach!(user: user, program: program, ships: ships, source: source, projects: false) if ships.any?
      end
      user.update_columns(ysws_import_checked_at: Time.current)
      false
    end
  end
end
