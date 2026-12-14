module UnifiedYsws
  # An approved ship as the new row of Battletown's "YSWS Project Submission" table: a hash of FIELD ID => value, and nothing else, built at push
  # time and sent in one request. It mirrors Save Point's row (hackclub/savepoint, AirtableFields.ship) field for field:
  #   Battletown Ship ID                    optional column "ship-<id>": the exact key a lookup after an unclear failure uses (our addition). With the column
  #                                         unmapped the key rides at the end of Additional Justification as "Battletown reference: ship-<id>-bt." (Row.marker)
  #   Code URL, Playable URL, Description   the ship's repo link, demo link and description (Markdown escaped: the field is rich text)
  #   First Name, Last Name, Email,         from Hack Club Auth at push time (Hca::Me.identity, the player's stored sign-in token), never stored
  #   Birthday, Address (Line 1/2), City,
  #   State / Province, ZIP / Postal Code,
  #   Country
  #   Screenshot                            a one-hour signed link to the ship's first screenshot in R2; Airtable copies the file when it makes the row
  #   Optional - Override Hours Spent       the ship's approved hours, to two decimals (each Battletown ship covers only the time since the last one)
  #   Justification - Hackatime ...         "name M/D/YYYY-M/D/YYYY, ..." and the Hackatime id, as the template asks
  #   Justification - Specific Technical Features   the reviewer's box on approval (the field id is optional in airtable.yml)
  #   Justification - Deflation ...         only when fewer hours were approved than coded: from how many to how many, and the reviewer's reason
  #   Justification - Alternate Tracking ...  only when Lapse time was counted (optional field id)
  #   Justification - Additional ...        who reviewed (their first name) and when, the hours approved, then commits, AI, art and Lapse figures, in two paragraphs
  #   Optional - Override Duplicate ...     only when the code URL or playable link is already in the Unified YSWS DB, or an earlier Battletown ship of it was
  #                                         approved; and, for a possible double claim, the facts plus the reviewer's typed reason for approving anyway
  #   Automation - Submit to Unified YSWS   true only when `tick_submit` is on AND the row is complete; otherwise an explicit false (a person looks the row
  #                                         over in Airtable and ticks it, which is what makes the base's automation copy it)
  # Never filled: "GitHub Username" (Hack Club Auth has none, and the repo owner may be somebody else) and
  # "Justification - Lapse Links" (Battletown keeps Lapse totals per ship, not each recording's link), and "Optional - Override Hours Spent
  # Justification" (left empty, as Save Point leaves it, so the template's formula joins the Justification fields). Never sent anywhere: the
  # phone number, the Slack id, the display name, the time zone, an order address.
  module Row
    module_function

    # `identity` is a Hca::Me::Identity, `screenshot_url` the signed link, `lookup` the read-only search of the Unified YSWS DB for the ship's code URL,
    # playable link and the player's email (UnifiedYsws::Lookup), or nil when it found nothing to say.
    def fields(ship, identity:, screenshot_url:, lookup: nil, config: Airtable::SubmissionConfig.current)
      address = identity&.address
      row = {
        ship_id: key(ship),
        code_url: ship.snapshot_value(:repo_url).presence,
        playable_url: ship.snapshot_value(:demo_url).presence,
        first_name: identity&.first_name,
        last_name: identity&.last_name,
        email: identity&.email,
        screenshot: ([ { "url" => screenshot_url } ] if screenshot_url.present?),
        description: rich_text(ship.snapshot_value(:description)),
        address_line_1: address&.line_1,
        address_line_2: address&.line_2,
        city: address&.city,
        state: address&.state,
        country: address&.country,
        zip: address&.postal_code,
        birthday: identity&.birthday&.iso8601,
        hours: hours(ship),
        justification_hackatime: hackatime_projects(ship),
        justification_hackatime_id: ship.user.hackatime_connection&.hackatime_uid,
        justification_deflation: deflation(ship),
        justification_technical: ship.technical_features.presence,
        justification_alternate: alternate_tracking(ship),
        justification_additional: with_reference(additional(ship), ship, config),
        duplicate_justification: duplicate_justification(ship, lookup)
      }
      fields = row.each_with_object({}) do |(name, value), mapped|
        id = config.field(name)
        mapped[id] = value if id && !value.nil?
      end
      # A checkbox goes after the nil filter, as Save Point puts it after compact_blank: false is a value. Ticked only when the config says so.
      fields[config.field(:submit_to_unified)] = config.tick_submit && missing(ship, identity, screenshot_url).empty? if config.field(:submit_to_unified)
      fields
    end

    # What Save Point's complete row has and this one would lack, as short codes (empty when complete). The push turns each into a status
    # before anything is built; this is the last word on the checkbox.
    def missing(ship, identity, screenshot_url)
      address = identity&.address
      [
        ("no_screenshot" if screenshot_url.blank?),
        ("no_playable_url" if ship.snapshot_value(:demo_url).blank?),
        ("no_email" if identity&.email.blank?),
        ("missing_name" if identity&.first_name.blank? || identity&.last_name.blank?),
        ("missing_birthday" if identity&.birthday.nil?),
        ("missing_address" unless address && [ address.line_1, address.city, address.postal_code, address.country ].all?(&:present?))
      ].compact
    end

    def key(ship) = "ship-#{ship.id}"

    # The key as it rides inside Additional Justification when the Ship ID column is not mapped. The trailing "-bt" keeps a text search for
    # "ship-12-bt" from ever matching inside "ship-123-bt".
    def marker(ship) = "ship-#{ship.id}-bt"

    # With no Ship ID column, the last sentence of Additional Justification, after a blank line, is the key a lookup after an unclear failure searches for.
    def with_reference(text, ship, config)
      return text if config.field(:ship_id).present?

      sentence = "Battletown reference: #{marker(ship)}."
      text.present? ? "#{text}\n\n#{sentence}" : sentence
    end

    # The ship's approved hours, rounded to two decimals as Save Point rounds them.
    def hours(ship) = (ship.approved_seconds.to_i / 3600.0).round(2)

    # The description is a rich text field, which reads Markdown: punctuation that would turn into formatting gets a backslash, line by line,
    # so the words arrive as typed (the same escaping as the NPS answers, Nps::AirtableRow).
    def rich_text(text)
      return nil if text.blank?

      text.to_s.gsub(/\r\n?/, "\n").split("\n", -1).map do |line|
        escaped = line.gsub(Nps::AirtableRow::MARKDOWN) { |char| "\\#{char}" }
        escaped.sub(Nps::AirtableRow::LINE_START) { |start| start.match?(/\A\d/) ? start.sub(/[.)]\z/) { |mark| "\\#{mark}" } : "\\#{start}" }
      end.join("\n")
    end

    # "7/20/2026", the date format of the template's descriptions and of Save Point's rows.
    def us_date(date) = date.strftime("%-m/%-d/%Y")

    def date_range(ship) = "#{us_date(ship.window_start_date)}-#{us_date(ship.window_end_date)}"

    def hours_text(hours)
      number = format("%.2f", hours).sub(/\.?0+\z/, "")
      "#{number} #{number == '1' ? 'hour' : 'hours'}"
    end

    # "space-farm 11/20/2026-11/24/2026, art 11/20/2026-11/24/2026", as the field's description in the template asks.
    def hackatime_projects(ship)
      names = Array(ship.hackatime_projects).compact_blank
      names.map { |name| "#{name} #{date_range(ship)}" }.join(", ").presence
    end

    # The three justification texts are UnifiedYsws::Justification (the handbook's standard for the hours justification).
    def deflation(ship) = Justification.deflation(ship)

    def additional(ship) = Justification.additional(ship)

    def alternate_tracking(ship) = Justification.alternate(ship)

    # Filled when the code URL or playable link is already on a record, as Save Point does (D-003, D-156): in the Unified YSWS DB from another program, an
    # earlier approved Battletown ship of the same project, or a Battletown row of another person on the same repo (a teammate, never named).
    # Two kinds of other-program record, by UnifiedYsws::Lookup:
    #   earlier   approved before this ship's window began: it cannot hold this ship's time, so the automatic sentence says the earlier time is not claimed again
    #   possible  could include this ship's time (a possible double claim): NO such sentence (not for the earlier records either, while one stands), since it would be untrue. The record is named with which tie
    #             matched, then the reviewer's typed reason for approving anyway (the `double_claim` override, ship.approval_overrides). The push never
    #             sends a row for a possible double claim that has no reason (UnifiedYsws::Push).
    def duplicate_justification(ship, lookup)
      parts = []
      earlier = lookup ? lookup.earlier : []
      if earlier.any?
        parts << "This #{earlier_subject(earlier)} is already in the Unified YSWS DB: #{earlier.map { |entry| record_text(entry) }.join('; ')}."
      end
      possible = lookup ? lookup.possible : []
      # The sentence that the earlier time is not claimed again is left out whenever a possible double claim stands: it would read as covering that record too.
      parts << "Battletown counts only Hackatime time from #{us_date(ship.window_start_date)} to #{us_date(ship.window_end_date)}, the dates of this ship, " \
               "so time those records counted before then is not claimed again." if earlier.any? && possible.empty?
      if possible.any?
        parts << "The Unified YSWS DB also has #{possible.size == 1 ? 'a record' : "#{possible.size} records"} from another program that may include time from this ship's dates " \
                 "(#{possible.map { |entry| record_text(entry, with_ties: true) }.join('; ')})."
        reason = ship.approval_overrides.to_h["double_claim"].to_s.squish
        parts << "Reviewer's reason for approving: #{reason.sub(/[.!?]*\z/, '.')}" if reason.present?
      end
      earlier_battletown = earlier_ships(ship)
      if earlier_battletown.any?
        parts << "This updates #{earlier_battletown.size == 1 ? 'an earlier Battletown ship' : "#{earlier_battletown.size} earlier Battletown ships"} of this project " \
                 "(#{earlier_battletown.map { |other| "approved #{us_date(other.reviewed_at.utc.to_date)}, #{hours_text(hours(other))} from #{date_range(other)}" }.join('; ')})."
        parts << "This record claims only the #{hours_text(hours(ship))} from #{date_range(ship)}, which no earlier ship claimed."
      end
      teammates = lookup ? lookup.teammates : []
      if teammates.any?
        parts << "This code URL is also in the Unified YSWS DB for another Battletown player on the same repo " \
                 "(#{teammates.map { |entry| record_text(entry) }.join('; ')}). This record is a different person and claims only their own Hackatime time, #{date_range(ship)}."
      end
      parts.join(" ").presence
    end

    # "code URL", "playable link" or "code URL or playable link", for the records the automatic sentence names.
    def earlier_subject(entries)
      kinds = entries.flat_map { |entry| entry.ties.map(&:kind) }.uniq
      [ ("code URL" if kinds.include?(:code_url)), ("playable link" if kinds.include?(:playable_url)) ].compact.join(" or ")
    end

    # Approved Battletown ships of the same project made before this one: their windows never overlap (Ships::Window).
    def earlier_ships(ship)
      Ship.where(project_id: ship.project_id, status: "approved").where(id: ...ship.id).order(:id).to_a
    end

    def record_text(entry, with_ties: false)
      date = parse_date(entry.approved_at)
      details = [ (date ? "approved #{us_date(date)}" : "approval date unknown"), (entry.hours ? hours_text(entry.hours) : "hours unknown") ]
      details.concat(entry.ties.map(&:label)) if with_ties
      "#{entry.program_names.join(', ').presence || 'unknown program'} (#{details.join(', ')})"
    end

    def parse_date(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      nil
    end
  end
end
