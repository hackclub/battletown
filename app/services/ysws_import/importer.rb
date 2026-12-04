require "tempfile"

module YswsImport
  # Stores ships for a person (ImportedShip) and makes each one a normal Battletown project (inactive: the one they pick becomes the active one,
  # ImportedShip#pick!). Each ship's screenshot is downloaded and re-encoded now, because the source's links expire.
  #
  # With `projects: false` the ships are only stored (an existing player is first asked whether to import them: YswsImport::Offer), and
  # their projects are made later, by ImportedShip#ensure_project!.
  #
  # Safe to repeat (a retry, a staff attach): a ship is keyed on its record id in the source, so a ship this person already holds is counted as
  # existing and gets no second project, and one another account holds is left alone and counted as taken. A person can have Project::MAX_PER_USER
  # projects, so newest ships come first and the ones that do not fit are not imported. A screenshot that cannot be fetched or read leaves the ship
  # without a picture; it never stops the import. All the downloads together get SCREENSHOT_BUDGET seconds, so a slow host cannot hold a sign-in.
  module Importer
    SCREENSHOT_BUDGET = 12
    SCREENSHOT_TIMEOUT = 4
    Result = Data.define(:created, :taken, :existing, :left_out)

    module_function

    def attach!(user:, program:, ships:, source: YswsImport.source, projects: true)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + SCREENSHOT_BUDGET
      created = taken = existing = left_out = 0
      room = Project::MAX_PER_USER - user.projects.count
      ships.sort_by { |ship| ship.approved_on || Date.new(1970, 1, 1) }.reverse.each do |ship|
        held = ImportedShip.find_by(ysws: program.key, record_id: ship.record_id)
        if held
          held.user_id == user.id ? existing += 1 : taken += 1
          next
        end
        if projects && room <= 0
          left_out += 1
          next
        end

        record = user.imported_ships.build(ysws: program.key, record_id: ship.record_id, title: ship.title, description: ship.description,
                                           code_url: ship.code_url, playable_url: ship.playable_url, approved_on: ship.approved_on, hours: ship.hours,
                                           screenshot: screenshot(ship, source, deadline))
        begin
          ImportedShip.transaction do
            record.save!
            room -= 1 if projects && record.ensure_project!
          end
          created += 1
        rescue ActiveRecord::RecordNotUnique
          taken += 1
        end
      end
      Result.new(created: created, taken: taken, existing: existing, left_out: left_out)
    end

    # The WebP bytes of the ship's screenshot, or nil.
    def screenshot(ship, source, deadline)
      return if ship.screenshot_url.blank? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      raw = source.screenshot_bytes(ship, timeout: SCREENSHOT_TIMEOUT)
      return if raw.blank?

      Tempfile.create([ "ysws-shot", ".bin" ], binmode: true) do |file|
        file.write(raw)
        file.flush
        ShipImages::Processor.call(file.path).content
      end
    rescue StandardError => error
      Rails.logger.info("YswsImport: a screenshot was skipped (#{error.class.name})")
      nil
    end
  end
end
