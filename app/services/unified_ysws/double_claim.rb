module UnifiedYsws
  # "Could the time this ship claims already be paid for by another program?" The same Hackatime time approved in two programs is a double claim, and a
  # repository can differ while the time is the same (the same playable link, or the same person and the same Hackatime project). Battletown asks the
  # Unified YSWS DB, read only, with ONE search per check (Airtable::Client#search_unified) and sorts what comes back (UnifiedYsws::Lookup): a row
  # from another program is a POSSIBLE DOUBLE CLAIM when it is tied to the ship (code URL, playable link, or same person naming one of the ship's
  # Hackatime projects) AND could include the ship's time (approved on or after the window's first day, or no approval date and not created before
  # it, or no date known).
  #
  # The result is a Verdict. A Verdict holds only what may be kept and shown: record ids, program names, dates, hours and which tie matched, a count,
  # and whether the check ran. Never an email, a name, an address or any free text of a row: those are used inside Lookup for one check and dropped.
  # The Verdict is cached per ship for LIVE_FOR (the review page, the approve request and Ships::Approve each ask, and one approval must make one
  # request), an "unchecked" one for only UNCHECKED_FOR so "try again" works. A check that cannot run (no token, an Airtable error or timeout, any
  # other failure) is an unchecked Verdict, never an exception: the review page and the approval must not break on an outage.
  #
  # Used by Ships::ApprovalBlockers (double_claim, double_claim_unchecked), Ships::Originality (the evidence line), UnifiedYsws::Push (a row is not
  # sent for a possible double claim nobody lifted) and `rake unified:audit_double_claims`.
  module DoubleClaim
    LIVE_FOR = 5.minutes
    UNCHECKED_FOR = 30.seconds
    CACHE_VERSION = "v4".freeze

    # kinds: "code_url", "playable_url", "person_project"; ties: the short labels ("same playable link"); phrases: the same ties as they read in a sentence.
    Claim = Data.define(:record_id, :programs, :approved_at, :created_at, :hours, :kinds, :ties, :phrases, :possible, :same_person, :ranges, :unranged) do
      def initialize(record_id:, programs:, approved_at:, created_at:, hours:, kinds:, ties:, phrases:, possible:, same_person:, ranges: [], unranged: []) = super
      def program = programs.join(", ").presence || "another program"

      # What the reviewer reads, naming the record: program, date, hours and which tie matched.
      def sentence(window_start)
        start = Row.us_date(window_start)
        amount = hours ? "#{Row.hours_text(hours)} " : ""
        tied = phrases.to_sentence(last_word_connector: ", and ", two_words_connector: " and ")
        date = Row.parse_date(approved_at)
        if date
          after = possible ? "after this ship's window began (#{start}), so the same time may already be paid for." : "before this ship's window began (#{start})."
          return "#{program} approved #{amount}on #{Row.us_date(date)} for #{tied}, #{after}"
        end

        added = Row.parse_date(created_at)
        "#{program} has a record of #{amount}with no approval date#{", added #{Row.us_date(added)}" if added} for #{tied}, " \
          "so it may include time from this ship's window (it began #{start}), and the same time may already be paid for."
      end

      def link(config) = "https://airtable.com/#{config.base_id}/#{config.table_id}/#{record_id}"
    end

    # status: :checked or :unchecked; claims: every other-program record tied to the ship (`possible` says which could include its time); recent: how many of
    # the player's other-program records approved since the window began no tie names (information only); reason: why it was not checked (a short code).
    MORE_NOTE = "more than %d records matched; only the first %d were read".freeze

    Verdict = Data.define(:status, :claims, :recent, :reason, :more) do
      def initialize(status:, claims:, recent:, reason:, more: false) = super

      def unchecked? = status == :unchecked

      # Said by Originality and the audit when the search filled its page: only the first rows were read.
      def more_note(config = Airtable::UnifiedLookupConfig.current) = (format(MORE_NOTE, config.lookup_max_records, config.lookup_max_records) if more)

      def possible = claims.select(&:possible)

      def to_cache = { "status" => status.to_s, "reason" => reason, "recent" => recent, "more" => more, "claims" => claims.map { |claim| claim.to_h.transform_keys(&:to_s) } }

      def self.from_cache(hash)
        claims = Array(hash["claims"]).map do |raw|
          Claim.new(record_id: raw["record_id"], programs: raw["programs"], approved_at: raw["approved_at"], created_at: raw["created_at"], hours: raw["hours"],
                    kinds: raw["kinds"], ties: raw["ties"], phrases: raw["phrases"], possible: raw["possible"], same_person: raw["same_person"] == true,
                    ranges: Array(raw["ranges"]), unranged: Array(raw["unranged"]))
        end
        new(status: hash["status"].to_sym, claims: claims, recent: hash["recent"].to_i, reason: hash["reason"], more: hash["more"] == true)
      end

      def self.unchecked(reason) = new(status: :unchecked, claims: [], recent: 0, reason: reason.to_s)
    end

    class << self
      # Tests only: a callable (ship, email) -> the records the search would return, in place of Airtable. Nil in production.
      attr_accessor :searcher

      # The Verdict for `ship`. Cached unless `force` (the audit, which reads fresh and leaves the cache alone). Never raises.
      def check(ship, force: false, client: nil, config: Airtable::UnifiedLookupConfig.current)
        unless force
          cached = Rails.cache.read(cache_key(ship))
          return Verdict.from_cache(cached) if cached.is_a?(Hash)
        end
        # The reviewer is waiting on the check made from the review path: shorter timeouts (the audit and the push keep the config's own).
        config = config.with(open_timeout: [ config.open_timeout, config.review_open_timeout ].min, read_timeout: [ config.read_timeout, config.review_read_timeout ].min) unless force
        verdict = fresh(ship, client: client, config: config)
        Rails.cache.write(cache_key(ship), verdict.to_cache, expires_in: verdict.unchecked? ? UNCHECKED_FOR : LIVE_FOR) unless force
        verdict
      end

      # The Lookup for a ship: one search (or none when there is nothing to search for). Raises Airtable::Error; callers decide what that means
      # (the push waits, a check says "unchecked"). `email` is the player's, in memory only.
      def lookup(ship, email:, client: nil, config: Airtable::UnifiedLookupConfig.current)
        code_key = CodeUrl.key(ship.snapshot_value(:repo_url))
        playable_key = CodeUrl.playable_key(ship.snapshot_value(:demo_url))
        email = email.to_s.strip.downcase.presence
        email = nil unless email&.match?(Airtable::Client::EMAIL_KEY)
        records = if code_key.nil? && playable_key.nil? && email.nil?
          []
        elsif client.nil? && searcher
          searcher.call(ship, email)
        else
          (client || Airtable::Client.new(config: config)).search_unified(code_key: code_key, playable_key: playable_key, email: email)
        end
        Lookup.new(records, ship: ship, key: code_key, playable_key: playable_key, email: email, config: config, more: records.respond_to?(:more) && records.more)
      end

      # The Verdict for a Lookup already made.
      def verdict(lookup)
        claims = lookup.others.map do |entry|
          Claim.new(record_id: entry.record_id, programs: entry.program_names, approved_at: entry.approved_at, created_at: entry.created_at, hours: entry.hours,
                    kinds: entry.ties.map { |tie| tie.kind.to_s }.uniq, ties: entry.ties.map(&:label), phrases: entry.ties.map { |tie| phrase(tie) }, possible: lookup.possible.include?(entry), same_person: entry.same_person == true,
                    ranges: entry.ranges, unranged: entry.unranged)
        end
        Verdict.new(status: :checked, claims: claims.sort_by { |claim| [ claim.approved_at.to_s, claim.record_id ] }, recent: lookup.count_recent, reason: nil, more: lookup.more)
      end

      private

      def fresh(ship, client:, config:)
        return Verdict.unchecked("no_token") unless searcher || client || Airtable::Client.token?

        verdict(lookup(ship, email: ship.user&.email, client: client, config: config))
      rescue Airtable::Error => error
        Verdict.unchecked(error.code.to_s.presence || "airtable_error")
      rescue StandardError => error
        Rails.logger.warn("unified.double_claim check failed (#{error.class})")
        Verdict.unchecked("check_failed")
      end

      def phrase(tie)
        case tie.kind
        when :code_url then "the same code URL"
        when :playable_url then "the same playable link"
        else "the same person, whose record names the Hackatime project #{tie.project}"
        end
      end

      # What the verdict depends on, so a reviewer's correction to a link starts a new check. Never the player's email.
      def cache_key(ship)
        parts = [ ship.snapshot_value(:repo_url), ship.snapshot_value(:demo_url), ship.window_start_date, Array(ship.hackatime_projects) ]
        "unified_double_claim/#{CACHE_VERSION}/ship-#{ship.id}/#{Digest::SHA256.hexdigest(parts.to_json).first(16)}"
      end
    end
  end
end
