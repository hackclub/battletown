module UnifiedYsws
  # An approved ship as the new row the Approved Projects table of the Unified YSWS Projects DB gets: a hash of FIELD ID => value, and nothing
  # else. Built at push time from the ship, its project and its user.
  #
  # It mirrors what Save Point's rows in that table carry (hackclub/savepoint, AirtableFields.ship, copied into the table by the Unified
  # automation), field for field, where Battletown holds the data:
  #   Code URL, Playable URL, Description   the ship's own repo link, demo link and description
  #   Email                                 the address on the account now (Hack Club Auth's, refreshed at every sign-in)
  #   GitHub Username                       the owner in the ship's GitHub URL
  #   YSWS                                  the Battletown program record
  #   Approved At                           the day the ship was approved (UTC)
  #   Override Hours Spent                  the ship's approved hours, to two decimals (each Battletown ship covers only the time since the last one)
  #   Override Hours Spent Justification    the sections Save Point's rows have: [HACKATIME], [DEFLATION JUSTIFICATION], [ADDITIONAL JUSTIFICATION]
  #   Override Duplicate Justification      only when the code URL is already in the table, or an earlier Battletown ship of the project was approved
  # Never sent, because Battletown does not hold them: first and last name, birthday, the address fields, the country and the screenshot
  # (Airtable::UnifiedConfig::NOT_HELD). Never sent either: the Slack id, the display name, the time zone, the user or ship id, an order address.
  #
  # A logical name with no field mapped in config/airtable.yml is left out (Airtable::UnifiedConfig#gaps names them).
  module Row
    module_function

    # `lookup` is what the read-only lookup found for this ship's code URL (UnifiedYsws::Lookup), or nil when it was not asked.
    def fields(ship, lookup: nil, config: Airtable::UnifiedConfig.current, app_url: ENV["APP_URL"])
      row = {
        code_url: ship.repo_url.presence,
        playable_url: ship.demo_url.presence,
        description: rich_text(ship.description),
        email: email(ship.user),
        github_username: CodeUrl.github_username(ship.repo_url),
        program: [ config.program_record_id ],
        approved_at: approved_on(ship),
        hours: hours(ship),
        hours_justification: hours_justification(ship, app_url: app_url),
        duplicate_justification: duplicate_justification(ship, lookup)
      }
      row.each_with_object({}) do |(name, value), fields|
        id = config.field(name)
        fields[id] = value if id && !value.nil?
      end
    end

    # The ship's approved hours, rounded to two decimals as Save Point rounds them.
    def hours(ship) = (ship.approved_seconds.to_i / 3600.0).round(2)

    def approved_on(ship) = ship.reviewed_at.utc.to_date.iso8601

    # The address on the account, when it looks like one (Airtable refuses the whole request over a bad address).
    def email(user)
      address = user.email.to_s.strip
      address if address.present? && address.length <= 254 && address.match?(URI::MailTo::EMAIL_REGEXP)
    end

    # The description is a rich text field, which reads Markdown: punctuation that would turn into formatting gets a backslash, line by line,
    # so the words arrive as typed (the same escaping as the NPS answers, Nps::AirtableRow).
    def rich_text(text)
      return nil if text.blank?

      text.to_s.gsub(/\r\n?/, "\n").split("\n", -1).map do |line|
        escaped = line.gsub(Nps::AirtableRow::MARKDOWN) { |char| "\\#{char}" }
        escaped.sub(Nps::AirtableRow::LINE_START) { |start| start.match?(/\A\d/) ? start.sub(/[.)]\z/) { |mark| "\\#{mark}" } : "\\#{start}" }
      end.join("\n")
    end

    # "7/20/2026", the date format of Save Point's rows (and of the YSWS handbook).
    def us_date(date) = date.strftime("%-m/%-d/%Y")

    def date_range(ship) = "#{us_date(ship.window_start_date)}-#{us_date(ship.window_end_date)}"

    def hours_text(hours)
      number = format("%.2f", hours).sub(/\.?0+\z/, "")
      "#{number} #{number == '1' ? 'hour' : 'hours'}"
    end

    # The sections Save Point's rows have in this field, in the same words where the data is the same. There is no [SPECIFIC TECHNICAL FEATURES]
    # section: Battletown's review form does not ask the reviewer for one (the description goes in its own field).
    def hours_justification(ship, app_url: nil)
      approved = hours(ship)
      coded = (ship.coded_seconds.to_i / 3600.0).round(2)
      sections = []
      hackatime = [ ("Hackatime ID: #{ship.user.hackatime_connection.hackatime_uid}" if ship.user.hackatime_connection) ]
      projects = Array(ship.hackatime_projects).compact_blank
      hackatime << "Hackatime Projects: #{projects.any? ? projects.map { |name| "#{name} #{date_range(ship)}" }.join(', ') : "none recorded, #{date_range(ship)}"}"
      sections << "[HACKATIME]\n#{hackatime.compact.join("\n")}"
      if approved < coded
        sections << "[DEFLATION JUSTIFICATION]\nDeflated from #{format('%g', coded)} to #{hours_text(approved)} by the Battletown reviewer. " \
                    "Battletown's review form records the approved hours, not a reason for the cut."
      end
      additional = [ "Approved in Battletown on #{us_date(ship.reviewed_at.utc.to_date)}: #{hours_text(approved)} of the #{hours_text(coded)} " \
                     "Hackatime counted on this project from #{us_date(ship.window_start_date)} to #{us_date(ship.window_end_date)}. " \
                     "Each Battletown ship claims only the time since the project's previous ship." ]
      link = review_link(ship, app_url)
      additional << "Review in Battletown: #{link}" if link
      sections << "[ADDITIONAL JUSTIFICATION]\n#{additional.join(' ')}"
      sections.join("\n\n")
    end

    # Filled when the code URL is already on a record, as Save Point does (D-003, D-156): in the Unified table from another program, an earlier
    # approved Battletown ship of the same project, or a Battletown row of another person on the same repo (a teammate, never named). Nil when
    # there is nothing to say.
    def duplicate_justification(ship, lookup)
      parts = []
      others = lookup ? lookup.others : []
      if others.any?
        parts << "This code URL is already in the Unified YSWS DB: #{others.map { |entry| record_text(entry) }.join('; ')}."
        parts << "Battletown counts only Hackatime time from #{us_date(ship.window_start_date)} to #{us_date(ship.window_end_date)}, the dates of this ship, " \
                 "so time those records counted before then is not claimed again."
      end
      earlier = earlier_ships(ship)
      if earlier.any?
        parts << "This updates #{earlier.size == 1 ? 'an earlier Battletown ship' : "#{earlier.size} earlier Battletown ships"} of this project " \
                 "(#{earlier.map { |other| "approved #{us_date(other.reviewed_at.utc.to_date)}, #{hours_text(hours(other))} from #{date_range(other)}" }.join('; ')})."
        parts << "This record claims only the #{hours_text(hours(ship))} from #{date_range(ship)}, which no earlier ship claimed."
      end
      teammates = lookup ? lookup.teammates : []
      if teammates.any?
        parts << "This code URL is also in the Unified YSWS DB for another Battletown player on the same repo " \
                 "(#{teammates.map { |entry| record_text(entry) }.join('; ')}). This record is a different person and claims only their own Hackatime time, #{date_range(ship)}."
      end
      parts.join(" ").presence
    end

    # Approved Battletown ships of the same project made before this one: their windows never overlap (Ships::Window).
    def earlier_ships(ship)
      Ship.where(project_id: ship.project_id, status: "approved").where(id: ...ship.id).order(:id).to_a
    end

    def record_text(entry)
      date = parse_date(entry.approved_at)
      details = [ (date ? "approved #{us_date(date)}" : "approval date unknown"), (entry.hours ? hours_text(entry.hours) : "hours unknown") ]
      "#{entry.program_names.join(', ').presence || 'unknown program'} (#{details.join(', ')})"
    end

    def parse_date(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      nil
    end

    # The ship's staff page, as Save Point links its own: only when the app's public URL is set (production), never a made-up host.
    def review_link(ship, app_url)
      base = URI.parse(app_url.to_s.strip)
      return unless base.is_a?(URI::HTTPS) && base.host.present?

      Rails.application.routes.url_helpers.admin_ship_url(ship, host: base.host, protocol: "https", port: base.port == 443 ? nil : base.port)
    rescue URI::InvalidURIError
      nil
    end
  end
end
