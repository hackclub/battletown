module UnifiedYsws
  # What the READ-ONLY search (Airtable::Client#search_unified with Airtable::UnifiedLookupConfig) found in the Unified YSWS DB's Approved Projects
  # table for one ship, sorted. Lives in memory for one ship: nothing here is stored or logged (the emails and the free text it compares are other
  # programs' data). A row is kept only when it is TIED to the ship, by at least one of:
  #
  #   :code_url        the same code URL (UnifiedYsws::CodeUrl.key, compared exactly after the search's substring match)
  #   :playable_url    the same playable link (UnifiedYsws::CodeUrl.playable_key, compared exactly)
  #   :person_project  the same person (the row's email is the player's) AND the row's "Override Hours Spent Justification" or "Description" names one
  #                    of the ship's Hackatime projects as a whole word, in any letter case (names under 3 characters are ignored)
  #
  # and then sorted:
  #
  #   others         tied rows from other programs (not linked to Battletown's own program record)
  #   possible       the others that COULD include this ship's time: approved on or after the first day of the ship's window, or with no approval
  #                  date and created then or later, or with neither date known. A row approved before the window began cannot contain time from it.
  #   earlier        the others tied by code URL or playable link that are not `possible`: an earlier record of the same project, which the
  #                  duplicate justification explains (Row.duplicate_justification)
  #   teammates      Battletown rows of the same code URL for another person (a teammate on the same repo), named without the person
  #   count_recent   information only: how many of the same person's other-program rows approved since the window began no tie names
  #
  # It is never used to recognise our own row: that is the exact "Battletown Ship ID" lookup in our own base (UnifiedYsws::Push).
  class Lookup
    NAME_MIN = 3

    # kind is :code_url, :playable_url or :person_project; project is the Hackatime project name for :person_project only.
    Tie = Data.define(:kind, :project) do
      def label
        case kind
        when :code_url then "same code URL"
        when :playable_url then "same playable link"
        else "same person and names the Hackatime project #{project}"
        end
      end
    end

    # `ranges`: [[Hackatime project, first day, last day (ISO)]] the row's text gives for a project it names (the Terra format); `unranged`: the projects it names at least once with
    # no range after the name. Only dates are kept, never the text.
    Entry = Data.define(:record_id, :program_ids, :program_names, :approved_at, :created_at, :hours, :email, :ties, :same_person, :ranges, :unranged) do
      def initialize(record_id:, program_ids:, program_names:, approved_at:, created_at:, hours:, email:, ties:, same_person:, ranges: [], unranged: []) = super
      def inspect = "#<UnifiedYsws::Lookup::Entry #{record_id}>"

      def code_or_playable? = ties.any? { |tie| tie.kind != :person_project }
    end

    attr_reader :entries, :count_recent, :more

    # `key` is the ship's code URL key and `playable_key` its playable link's key (either may be nil), `email` the player's.
    def initialize(records, ship:, key:, email:, config: Airtable::UnifiedLookupConfig.current, playable_key: nil, more: false)
      @more = more
      @ship = ship
      @email = email.to_s.strip.downcase
      @config = config
      @key = key
      @playable_key = playable_key
      @names = Array(ship.hackatime_projects).map { |name| name.to_s.strip }.select { |name| name.length >= NAME_MIN }.uniq
      @count_recent = 0
      @entries = Array(records).filter_map { |record| entry(record) }
    end

    def others = entries.reject { |entry| ours?(entry) }

    def possible = others.select { |entry| could_include?(entry) }

    def earlier = others.select { |entry| entry.code_or_playable? && !could_include?(entry) }

    def teammates = entries.select { |entry| ours?(entry) && entry.ties.any? { |tie| tie.kind == :code_url } && entry.email.present? && !entry.same_person }

    def inspect = "#<UnifiedYsws::Lookup #{entries.size} rows>"

    private

    def ours?(entry) = entry.program_ids.include?(@config.program_record_id)

    def programs(fields) = Array(fields[@config.field(:program)]).map(&:to_s)

    def same_email?(fields) = @email.present? && first(fields[@config.field(:email)]).to_s.strip.downcase == @email

    def entry(record)
      fields = record["fields"].to_h
      same_person = same_email?(fields)
      ties = []
      ties << Tie.new(:code_url, nil) if @key && CodeUrl.key(first(fields[@config.field(:code_url)])) == @key
      ties << Tie.new(:playable_url, nil) if @playable_key && CodeUrl.playable_key(first(fields[@config.field(:playable_url)])) == @playable_key
      ties.concat(named_projects(fields).map { |name| Tie.new(:person_project, name) }) if same_person
      approved = day(fields[@config.field(:approved_at)])
      created = day(fields[@config.field(:created)]) || day(record["createdTime"])
      if ties.empty?
        @count_recent += 1 if same_person && !programs(fields).include?(@config.program_record_id) && could_include_day?(approved || created)
        return
      end

      Entry.new(
        record_id: record["id"],
        program_ids: programs(fields),
        program_names: Array(fields[@config.field(:program_name)]).flat_map { |name| name.to_s.split(",") }.map(&:strip).compact_blank,
        approved_at: approved,
        created_at: created,
        hours: (Float(first(fields[@config.field(:hours)]), exception: false) if fields[@config.field(:hours)]),
        email: first(fields[@config.field(:email)]).to_s.strip.presence,
        ties: ties,
        same_person: same_person,
        ranges: ranges_for(fields, ties),
        unranged: unranged_for(fields, ties)
      )
    end

    # A field that may come back as a one-element list (a lookup or rollup): its first value.
    def first(value) = value.is_a?(Array) ? value.first : value

    def day(value) = first(value).to_s.first(10).presence

    # The ship's Hackatime project names that the row's hours justification or description names as a whole word (letters and digits on either side
    # make it part of another word), in any letter case. The text is read here and dropped.
    def named_projects(fields)
      text = [ @config.field(:hours_justification), @config.field(:description) ].flat_map { |id| Array(fields[id]) }.join(" ")
      return [] if text.blank?

      @names.select { |name| names_project?(text, name) }
    end

    def text_of(fields) = [ @config.field(:hours_justification), @config.field(:description) ].flat_map { |id| Array(fields[id]) }.join(" ")

    # The dated ranges after each match of a named project: [[name, from, to]].
    def ranges_for(fields, ties)
      text = text_of(fields)
      ties.select { |tie| tie.kind == :person_project }.flat_map do |tie|
        matches_of(text, tie.project).filter_map { |match| (range = parse_range(text[match.end(0)..])) && [ tie.project, range.first.iso8601, range.last.iso8601 ] }
      end.uniq
    end

    def unranged_for(fields, ties)
      text = text_of(fields)
      ties.select { |tie| tie.kind == :person_project }.filter_map { |tie| tie.project if matches_of(text, tie.project).any? { |match| parse_range(text[match.end(0)..]).nil? } }.uniq
    end

    def matches_of(text, name) = text.to_enum(:scan, project_pattern(name)).map { Regexp.last_match }.select { |match| whole_name?(text, match) }

    def parse_range(after)
      range = after.to_s.match(RANGE) or return
      [ Date.new(range[3].to_i, range[1].to_i, range[2].to_i), Date.new(range[6].to_i, range[4].to_i, range[5].to_i) ].then { |from, to| from <= to ? [ from, to ] : nil }
    rescue Date::Error
      nil
    end

    # A hyphen or a dot inside a longer name is part of that name ("Universal-Existence" is not "Universal-Existence-WebOS", "site" is not "site.github.io"),
    # but a dot or comma that ends a sentence is not. The boundaries are checked in Ruby, not with look-behinds in the pattern: a case-insensitive look-behind
    # raised RegexpError ("invalid pattern in look-behind") on some texts in production (Ruby 3.4), which made the whole check "unchecked" (2026-12-21, ships 109 and 114).
    def project_pattern(name) = /#{Regexp.escape(name)}/i

    WORD = /[[:alnum:]_]/

    def whole_name?(text, match)
      first, last = match.begin(0), match.end(0)
      before = first.positive? ? text[first - 1] : nil
      before2 = first > 1 ? text[first - 2] : nil
      after = text[last]
      after2 = text[last + 1]
      return false if before && (before.match?(WORD) || before == "-")
      return false if before == "." && before2&.match?(WORD)
      return false if after && (after.match?(WORD) || after == "-")
      return false if after == "." && after2&.match?(WORD)

      true
    end

    RANGE = %r{\A\s*:?\s*\(?(\d{1,2})/(\d{1,2})/(\d{4})\s*[-\u2013\u2014]\s*(\d{1,2})/(\d{1,2})/(\d{4})}

    # Does the text name the project as a whole name, at a time that could include the ship's? Where the name is followed by a date range (the Terra
    # format "Hackatime Projects: name 10/12/2026-10/18/2026"), a range that ended before the ship's window began cannot. No parsable range: it can.
    def names_project?(text, name)
      matches = text.to_enum(:scan, project_pattern(name)).map { Regexp.last_match }.select { |match| whole_name?(text, match) }
      matches.any? { |match| !range_before_window?(text[match.end(0)..]) }
    end

    def range_before_window?(after)
      range = after.to_s.match(RANGE) or return false
      last = Date.new(range[6].to_i, range[4].to_i, range[5].to_i)
      @ship.window_start_date.present? && last < @ship.window_start_date
    rescue Date::Error
      false
    end

    # Could this row's approved time include the ship's? Its approval date, else its creation date, on or after the window's first day; unknown is possible.
    def could_include?(entry) = could_include_day?(entry.approved_at || entry.created_at)

    def could_include_day?(text)
      return true if text.blank?

      Date.iso8601(text) >= @ship.window_start_date
    rescue Date::Error
      true
    end
  end
end
