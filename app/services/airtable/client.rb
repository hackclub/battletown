require "net/http"
require "json"

module Airtable
  # The whole of Battletown's contact with Airtable, and deliberately small: it can CREATE rows in one table, READ rows back, and UPDATE the
  # NPS rows it created. There is no delete, upsert or schema method here, and `send_request` refuses every verb but GET, POST and PATCH and
  # every path but the records path of the table its config names: the NPS table of the Unified YSWS Projects DB (Airtable::Config),
  # Battletown's own submission table (Airtable::SubmissionConfig), or the Unified "Approved Projects" table for a read
  # (Airtable::UnifiedLookupConfig, which is read only: a create with it is refused). That config's one POST is `search_unified`, which sends a filter
  # in the body to the table's `listRecords` path: Airtable's way to search with a formula that must not travel in a URL (it holds an email). It only
  # reads, and send_request lets a POST through for that config at that path and nowhere else. PATCH goes to two places only. To the NPS table's records
  # path, from `update_records`, and changes only the fields of a survey answer (UPDATE_FIELDS) in rows named by id: a person's entry for a day is one
  # row, and it is updated when they add to it the same day. And to the Loops users table's records path, from `sync_contacts`, the one upsert: rows
  # matched on Email, only the Loops fields (LoopsConfig::LOGICAL_FIELDS), in Battletown's own base (Loops::UserSync).
  # test/services/airtable/create_only_test.rb fails if anything in app/ or lib/ grows another way to write.
  #
  #   client = Airtable::Client.new
  #   client.create_records([ { "fldScore" => 9 } ])   # => [ "recXXXXXXXXXXXXXX" ] (ids, in the order sent)
  #   client.update_records("recXXXXXXXXXXXXXX" => { "fldScore" => 7 }) # => [ "recXXXXXXXXXXXXXX" ] (NPS rows only)
  #   client.find_by_marker("bt-nps-3f9a1c2b7d4e8a60") # => "recXXXXXXXXXXXXXX" or nil (NPS rows)
  #   Airtable::Client.new(config: Airtable::LoopsConfig.current).sync_contacts([ { "fldEmail" => "pat@example.com", ... } ]) # => [ "rec..." ]
  #   Airtable::Client.new(config: Airtable::SubmissionConfig.current).find_by_field_value(:ship_id, "ship-42") # => [ "rec..." ] (exact key)
  #   Airtable::Client.new(config: Airtable::UnifiedLookupConfig.current).find_by_code_url("github.com/someone/game")
  #                                                    # => [ { "id" => "rec...", "fields" => { "fld..." => ... } } ] (read only)
  #   Airtable::Client.new(config: Airtable::UnifiedLookupConfig.current).search_unified(code_key: "github.com/a/b", playable_key: "a.github.io/b", email: "pat@example.com")
  #                                                    # => [ { "id" => "rec...", "createdTime" => "...", "fields" => { ... } } ] (read only, one request)
  #
  # Also: Airtable::Client.new(config: Airtable::SubmissionConfig.current).find_by_text(:justification_additional, "ship-42-bt") # => [ "rec..." ]
  #
  # This app only ever CREATES rows (NPS answers, approved ships), UPDATES the NPS rows it created, and makes those read-only look-ups. It never
  # deletes, and never uses the token for anything else: the token is shared with other uses outside this app (ENV["AIRTABLE_TOKEN"], the one
  # and only name it is read from).
  #
  # The token comes from ENV["AIRTABLE_TOKEN"] at construction, goes only into the Authorization header, and
  # is never logged, returned, or put in an error: this class logs nothing, errors are Airtable::Error with a short code, and `inspect` hides it.
  # Calls pace themselves (Airtable::Pacer). Nothing is retried here: the caller knows whether a retry is safe (see Nps::AirtablePush).
  class Client
    UPDATE = "PATCH" # the one verb that changes a row: update_records (NPS table) and sync_contacts (Loops users table), and nothing else
    VERBS = [ "GET", "POST", UPDATE ].freeze
    # What an update may change in an NPS row: the answer and its time. Never the program link, the email or the marker.
    UPDATE_FIELDS = %i[score doing_well improve answered_at].freeze
    MAX_BODY_BYTES = 1_000_000
    MAX_RETRY_AFTER = 3600
    RECORD_ID = /\Arec[A-Za-z0-9]{14}\z/
    MARKER = /\A[a-z0-9-]{1,40}\z/
    # A normalised code URL ("github.com/owner/repo", "gitlab.com/group/sub/repo", "git.sr.ht/~user/repo"): it goes inside a formula's quotes, so only characters that cannot end it.
    CODE_KEY = %r{\A[a-z0-9][a-z0-9./_~-]{7,250}\z}
    # A playable link's key (UnifiedYsws::CodeUrl.playable_key) goes inside the same quotes, so it must fit the same pattern.
    PLAYABLE_KEY = CODE_KEY
    # An email in a formula's quotes: lowercase, no quote, backslash, brace, space or control character, so nothing in it can end the string.
    EMAIL_KEY = /\A[a-z0-9._%+-]{1,64}@[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,24}\z/
    # The one path (after the table's records path) a read-only config may POST to: Airtable's search, which never changes a row.
    LIST_RECORDS = "listRecords"

    # What search_unified returns: the rows (an Array), and `more` when Airtable says others matched too (an offset came back) or the search filled
    # lookup_max_records (so there may be more). Not paged: the caller says so.
    class Results < Array
      attr_accessor :more
    end
    LOOPBACK = %w[127.0.0.1 ::1 localhost].freeze
    # Raised before a connection exists: nothing was sent.
    CONNECT_ERRORS = [ SocketError, SystemCallError, Net::OpenTimeout, OpenSSL::SSL::SSLError, IOError ].freeze
    # Raised after the request was written: it may have landed.
    TRANSPORT_ERRORS = [ Net::ReadTimeout, Net::WriteTimeout, EOFError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError ].freeze

    # Stripped: a token pasted into an env var with a trailing newline would make Net::HTTP refuse the header on every run (an ArgumentError,
    # not an Airtable::Error), leaving the claimed rows in flight forever.
    def self.env_token = ENV["AIRTABLE_TOKEN"].to_s.strip.presence

    def self.token? = env_token.present?

    def initialize(config: Config.current, token: self.class.env_token, pacer: nil)
      @config = config
      @token = token.to_s.strip.presence
      @uri = URI.parse(config.base_url)
      raise ArgumentError, "Airtable must be reached over https" unless @uri.is_a?(URI::HTTPS) || (@uri.is_a?(URI::HTTP) && LOOPBACK.include?(@uri.host))
      raise ArgumentError, "the Airtable base and table are not set" if config.base_id.blank? || config.table_id.blank?

      @pacer = pacer || Pacer.shared(config.min_interval)
    end

    # Creates one row per element of `rows` (hashes of field id => value, at most batch_size of them) in one request. Returns the new
    # record ids in the order sent. Atomic on Airtable's side: a refusal creates none of them.
    def create_records(rows)
      raise ArgumentError, "this config is read only: nothing may be created with it" if read_only?
      raise ArgumentError, "between 1 and #{@config.batch_size} rows per request" unless rows.size.between?(1, @config.batch_size)

      body = { "typecast" => false, "records" => rows.map { |fields| { "fields" => fields } } }.to_json
      ids = records_in(send_request("POST", body: body)).map { |record| record["id"] }
      raise Error::ServerError.new(code: "bad_response", status: 200) unless ids.size == rows.size && ids.all? { |id| id.to_s.match?(RECORD_ID) }

      ids
    end

    # Changes the given fields of NPS rows Battletown created: `changes` is { record id => { field id => value } }, at most batch_size rows, and
    # every field id one of UPDATE_FIELDS. Airtable's PATCH leaves every field that is not sent as it is. Returns the ids Airtable updated.
    # Atomic on Airtable's side, and safe to send again (the same values twice change nothing). Only with the NPS table's config.
    def update_records(changes)
      raise ArgumentError, "only the NPS table's rows may be updated" unless nps_table?
      raise ArgumentError, "between 1 and #{@config.batch_size} rows per request" unless changes.is_a?(Hash) && changes.size.between?(1, @config.batch_size)
      raise ArgumentError, "rows are named by their record id" unless changes.keys.all? { |id| id.to_s.match?(RECORD_ID) }

      allowed = UPDATE_FIELDS.filter_map { |name| @config.field(name) }
      unless changes.values.all? { |fields| fields.is_a?(Hash) && fields.any? && (fields.keys - allowed).empty? }
        raise ArgumentError, "an update may only change #{UPDATE_FIELDS.join(', ')}"
      end

      body = { "typecast" => false, "records" => changes.map { |id, fields| { "id" => id, "fields" => fields } } }.to_json
      ids = records_in(send_request(UPDATE, body: body)).map { |record| record["id"] }
      raise Error::ServerError.new(code: "bad_response", status: 200) unless ids.sort == changes.keys.sort

      ids
    end

    # Sends one Loops user per element of `rows` (hashes of field id => value, at most batch_size of them, each with its Email) to the Loops users
    # table in one request. Airtable matches on the Email field: a row that has it is changed (only the fields sent), one that does not is created.
    # Returns the record ids, one per row in the order sent. Safe to send again (the same values twice change nothing). Only with the Loops config,
    # only its Loops fields, and never two rows with the same email in one request (Airtable refuses that).
    def sync_contacts(rows)
      raise ArgumentError, "only the Loops users table is synced" unless loops_table?
      raise ArgumentError, "between 1 and #{@config.batch_size} rows per request" unless rows.is_a?(Array) && rows.size.between?(1, @config.batch_size)

      email = @config.field(:email)
      allowed = LoopsConfig::LOGICAL_FIELDS.filter_map { |name| @config.field(name) }
      raise ArgumentError, "the Loops fields are not all set up" unless email && allowed.size == LoopsConfig::LOGICAL_FIELDS.size
      unless rows.all? { |fields| fields.is_a?(Hash) && fields[email].to_s.strip.present? && (fields.keys - allowed).empty? }
        raise ArgumentError, "a row needs its Email and may only carry the Loops fields"
      end
      raise ArgumentError, "an email may be in a request only once" unless rows.map { |fields| fields[email].to_s.strip.downcase }.uniq.size == rows.size

      body = { "typecast" => false, "performUpsert" => { "fieldsToMergeOn" => [ email ] }, "records" => rows.map { |fields| { "fields" => fields } } }.to_json
      ids = records_in(send_request(UPDATE, body: body)).map { |record| record["id"] }
      raise Error::ServerError.new(code: "bad_response", status: 200) unless ids.size == rows.size && ids.all? { |id| id.to_s.match?(RECORD_ID) }

      ids
    end

    # Read-only: the id of the row whose Tags hold `marker`, or nil. The only field asked for back is the marker's own, so no email or
    # answer ever comes back.
    def find_by_marker(marker)
      raise ArgumentError, "the marker must be lowercase letters, digits and dashes" unless marker.to_s.match?(MARKER)
      raise ArgumentError, "no marker field is mapped" unless @config.marker?

      query = URI.encode_www_form(
        "filterByFormula" => %(FIND("#{marker}", {#{@config.marker_field_name}})), "maxRecords" => 1,
        "returnFieldsByFieldId" => "true", "fields[]" => @config.field(:marker)
      )
      id = records_in(send_request("GET", query: query)).first&.fetch("id", nil)
      return nil if id.nil?
      raise Error::ServerError.new(code: "bad_response", status: 200) unless id.to_s.match?(RECORD_ID)

      id
    end

    # Read-only: the ids of the rows whose field `logical` (a field id from the config) is exactly `value`, at most 2 (two would mean a duplicate).
    # The formula names the field by its ID, so a renamed field still matches, and the value is a short key ("ship-42") that is escaped anyway. Asks
    # back for that one field only, so nothing personal ever comes back. The submission table's "Battletown Ship ID" (SubmissionConfig).
    def find_by_field_value(logical, value)
      id = @config.respond_to?(:fields) && @config.field(logical)
      raise ArgumentError, "no field is mapped for #{logical}" unless id.to_s.match?(/\Afld[A-Za-z0-9]{14}\z/)
      raise ArgumentError, "the value must be a short key of letters, digits and dashes" unless value.to_s.match?(MARKER)

      escaped = value.to_s.gsub("\\") { "\\\\" }.gsub('"') { '\\"' }
      query = URI.encode_www_form(
        [ [ "filterByFormula", %({#{id}} = "#{escaped}") ], [ "maxRecords", 2 ], [ "returnFieldsByFieldId", "true" ], [ "fields[]", id ] ]
      )
      records_in(send_request("GET", query: query)).map do |record|
        record_id = record["id"]
        raise Error::ServerError.new(code: "bad_response", status: 200) unless record_id.to_s.match?(RECORD_ID)

        record_id
      end
    end

    # Read-only: the ids of the rows whose text field `logical` contains `marker`, at most 2. Used when the table has no Ship ID column: the key is
    # the last sentence of Additional Justification ("Battletown reference: ship-12-bt.", UnifiedYsws::Row.marker, whose "-bt" end keeps ship-12-bt
    # from matching inside ship-123-bt). The formula names the field by its ID; only that one field is asked for back.
    def find_by_text(logical, marker)
      id = @config.respond_to?(:fields) && @config.field(logical)
      raise ArgumentError, "no field is mapped for #{logical}" unless id.to_s.match?(/\Afld[A-Za-z0-9]{14}\z/)
      raise ArgumentError, "the marker must be lowercase letters, digits and dashes" unless marker.to_s.match?(MARKER)

      query = URI.encode_www_form(
        [ [ "filterByFormula", %(FIND("#{marker}", {#{id}})) ], [ "maxRecords", 2 ], [ "returnFieldsByFieldId", "true" ], [ "fields[]", id ] ]
      )
      records_in(send_request("GET", query: query)).map do |record|
        record_id = record["id"]
        raise Error::ServerError.new(code: "bad_response", status: 200) unless record_id.to_s.match?(RECORD_ID)

        record_id
      end
    end

    # Read-only: the rows whose code URL contains `key` (a normalised code URL, UnifiedYsws::CodeUrl.key), at most lookup_max_records of them,
    # with only the fields the duplicate justification needs. The Unified "Approved Projects" table (UnifiedLookupConfig), as Save Point reads it.
    # What comes back is used in memory for one ship and never stored or logged.
    def find_by_code_url(key)
      raise ArgumentError, "the code URL key must be a normalised URL" unless key.to_s.match?(CODE_KEY)
      raise ArgumentError, "this config has no code URL field" unless @config.respond_to?(:code_url_field_name)

      wanted = %i[code_url program approved_at hours email program_name].filter_map { |name| @config.field(name) }
      query = URI.encode_www_form(
        [ [ "filterByFormula", %(FIND("#{key}", LOWER({#{@config.code_url_field_name}}))) ], [ "maxRecords", @config.lookup_max_records ],
          [ "returnFieldsByFieldId", "true" ], *wanted.map { |id| [ "fields[]", id ] } ]
      )
      records_in(send_request("GET", query: query)).map do |record|
        id = record["id"]
        raise Error::ServerError.new(code: "bad_response", status: 200) unless id.to_s.match?(RECORD_ID)

        { "id" => id, "fields" => record["fields"].is_a?(Hash) ? record["fields"].slice(*wanted) : {} }
      end
    end

    # Read-only, ONE request: the rows of the Unified "Approved Projects" table that carry this code URL (`code_key`), this playable link
    # (`playable_key`), or this email (`email`), at most lookup_max_records of them, with only the fields a possible-double-claim check needs. Sent as a
    # POST of the filter in a JSON body to the table's listRecords path (a search, not a write), so the email is never in a URL or a log line.
    # A term left out (nil) is left out of the formula; a term that fails its pattern raises ArgumentError (never escaped: a value that could end the
    # string is refused). No term at all raises too. What comes back is used in memory for one ship and never stored or logged.
    def search_unified(code_key: nil, playable_key: nil, email: nil)
      raise ArgumentError, "this config has no search fields" unless @config.respond_to?(:playable_url_field_name) && @config.read_only?

      code_key = code_key.presence
      playable_key = playable_key.presence
      email = email.to_s.strip.downcase.presence
      raise ArgumentError, "the code URL key must be a normalised URL" if code_key && !code_key.to_s.match?(CODE_KEY)
      raise ArgumentError, "the playable link key must be a normalised URL" if playable_key && !playable_key.to_s.match?(PLAYABLE_KEY)
      raise ArgumentError, "the email must be a plain address" if email && !email.match?(EMAIL_KEY)

      terms = [
        (%(FIND("#{code_key}", LOWER({#{@config.code_url_field_name}}))) if code_key),
        (%(FIND("#{playable_key}", LOWER({#{@config.playable_url_field_name}}))) if playable_key),
        (%(LOWER({#{@config.email_field_name}}) = "#{email}") if email)
      ].compact
      raise ArgumentError, "nothing to search for" if terms.empty?

      wanted = @config.fields.values
      body = { "filterByFormula" => "OR(#{terms.join(', ')})", "maxRecords" => @config.lookup_max_records, "returnFieldsByFieldId" => true, "fields" => wanted }
      response = send_request("POST", body: JSON.generate(body), path: "#{@config.records_path}/#{LIST_RECORDS}")
      rows = records_in(response).map do |record|
        id = record["id"]
        raise Error::ServerError.new(code: "bad_response", status: 200) unless id.to_s.match?(RECORD_ID)

        { "id" => id, "createdTime" => record["createdTime"].to_s.first(30).presence, "fields" => record["fields"].is_a?(Hash) ? record["fields"].slice(*wanted) : {} }
      end
      Results.new(rows).tap { |results| results.more = parse(response)&.fetch("offset", nil).present? || rows.size >= @config.lookup_max_records }
    end

    # Read-only: every row of the Unified NPS table linked to this program (Config#program_name), as { "id", "createdTime", "fields" }, with only
    # the score, email and answer time asked back (never the two free-text answers). Follows Airtable's pages, at most MAX_PAGES; `more` on the
    # result says a page limit cut it short. /admin/nps reads its numbers from here (Nps::UnifiedStats), in memory, the email only to tell one
    # person from another. Raises Airtable::Error like every other call here.
    def list_nps_rows
      raise ArgumentError, "only the NPS table's config lists its rows" unless nps_table?

      program = @config.field(:program)
      raise ArgumentError, "no program field is mapped" unless program

      formula = %(FIND("#{@config.program_name}", ARRAYJOIN({#{program}})))
      wanted = %i[score email answered_at].filter_map { |name| @config.field(name) }
      rows = Results.new
      offset = nil
      MAX_PAGES.times do
        params = [ [ "filterByFormula", formula ], [ "pageSize", 100 ], [ "returnFieldsByFieldId", "true" ] ] + wanted.map { |id| [ "fields[]", id ] }
        params << [ "offset", offset ] if offset
        response = send_request("GET", query: URI.encode_www_form(params))
        records_in(response).each do |record|
          id = record["id"]
          raise Error::ServerError.new(code: "bad_response", status: 200) unless id.to_s.match?(RECORD_ID)

          rows << { "id" => id, "createdTime" => record["createdTime"].to_s.first(30).presence, "fields" => record["fields"].is_a?(Hash) ? record["fields"].slice(*wanted) : {} }
        end
        offset = parse(response)&.fetch("offset", nil)
        break if offset.blank?
      end
      rows.more = offset.present?
      rows
    end

    # Read-only: every row of the approved-projects table whose program name (a rollup) contains `program`, as { "id" => ..., "fields" => {...} }.
    # Only the named fields come back. Follows Airtable's pages (at most MAX_PAGES). Raises Airtable::Error like every other call here.
    MAX_PAGES = 20
    ATTACHMENT_HOSTS = %w[airtableusercontent.com dl.airtable.com].freeze
    MAX_ATTACHMENT_BYTES = 8_000_000

    def list_program_rows(program:, table: Config.projects)
      raise ArgumentError, "program must be plain letters, digits and spaces" unless program.to_s.match?(/\A[A-Za-z0-9 ]{1,40}\z/)

      path = Config.records_path_for(table.base_id, table.table_id)
      formula = %(FIND("#{program}", ARRAYJOIN({#{table.program_field}})))
      fields = (table.fields + table.email_fields).uniq
      rows = []
      offset = nil
      MAX_PAGES.times do
        params = [ [ "filterByFormula", formula ], [ "pageSize", 100 ] ] + fields.map { |name| [ "fields[]", name ] }
        params << [ "offset", offset ] if offset
        response = send_request("GET", query: URI.encode_www_form(params), path: path)
        rows.concat(records_in(response))
        offset = parse(response)&.fetch("offset", nil)
        break if offset.blank?
      end
      rows
    end

    # Read-only: the bytes of one attachment (a screenshot) from Airtable's file host. No token is sent (the links are signed), only https links to
    # the allowed hosts are fetched, a redirect is not followed and a file over MAX_ATTACHMENT_BYTES is refused. Raises Airtable::Error.
    def download_attachment(url, timeout: nil)
      uri = URI.parse(url.to_s)
      unless uri.is_a?(URI::HTTPS) && ATTACHMENT_HOSTS.any? { |host| uri.host == host || uri.host.to_s.end_with?(".#{host}") }
        raise Error.new("bad_attachment_link")
      end

      @pacer.wait!
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = timeout || @config.open_timeout
      http.read_timeout = timeout || @config.read_timeout
      begin
        http.start
      rescue *CONNECT_ERRORS
        raise Error::ConnectionFailed
      end
      response = begin
        http.request(Net::HTTP::Get.new(uri.request_uri))
      rescue Net::ReadTimeout, Net::WriteTimeout
        raise Error::Timeout
      rescue *TRANSPORT_ERRORS
        raise Error.new("connection_lost")
      end
      raise Error::NotFound unless response.code.to_i == 200
      raise Error.new("attachment_too_big") if response.body.to_s.bytesize > MAX_ATTACHMENT_BYTES

      response.body.to_s.b
    rescue URI::InvalidURIError
      raise Error.new("bad_attachment_link")
    ensure
      http.finish if http&.started?
    end

    def inspect = "#<#{self.class.name}>"

    private

    def read_only? = @config.respond_to?(:read_only?) && @config.read_only?

    # Where a read-only config's search goes: the records path plus listRecords. The only POST such a config may send.
    def search_path = "#{@config.records_path}/#{LIST_RECORDS}"

    # The NPS table's config (not the submission table, not the lookup, not a variant of either).
    def nps_table? = @config.instance_of?(Config)

    # The Loops users table's config.
    def loops_table? = @config.instance_of?(LoopsConfig)

    # The one place a request leaves this class. Anything but a create or a read of the configured table's records path (or, for the
    # read-only import, the path it names), or an update of the NPS table's records path or a sync of the Loops users table's, is refused before the network.
    def send_request(verb, body: nil, query: nil, path: @config.records_path)
      raise ArgumentError, "Airtable::Client only creates, reads, updates NPS rows and syncs Loops users" unless VERBS.include?(verb)
      raise ArgumentError, "this config is read only" if verb != "GET" && read_only? && !(verb == "POST" && path == search_path)
      raise ArgumentError, "only the NPS and Loops users tables' records paths may be changed" if verb == UPDATE && !((nps_table? || loops_table?) && path == @config.records_path && query.nil?)
      raise ArgumentError, "the Loops users table is only synced, never created in or read" if loops_table? && verb != UPDATE
      raise Error::NoToken unless @token

      @pacer.wait!
      request = { "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, UPDATE => Net::HTTP::Patch }.fetch(verb).new(query ? "#{path}?#{query}" : path)
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/json"
      if body
        request["Content-Type"] = "application/json"
        request.body = body
      end
      interpret(perform(request), update: verb == UPDATE)
    end

    def perform(request)
      http = Net::HTTP.new(@uri.host, @uri.port)
      http.use_ssl = @uri.is_a?(URI::HTTPS)
      http.open_timeout = @config.open_timeout
      http.read_timeout = @config.read_timeout
      http.write_timeout = @config.read_timeout
      begin
        http.start
      rescue *CONNECT_ERRORS
        raise Error::ConnectionFailed
      end
      begin
        http.request(request)
      rescue Net::ReadTimeout, Net::WriteTimeout
        raise Error::Timeout
      rescue *TRANSPORT_ERRORS
        raise Error.new("connection_lost", ambiguous: true)
      end
    ensure
      http.finish if http&.started?
    end

    # `update`: the request was an update, so a refusal that names a missing row is about that one row (row_missing), not the table.
    def interpret(response, update: false)
      status = response.code.to_i
      return response if status == 200
      raise Error::RateLimited, retry_after(response) if status == 429
      raise Error::Unauthorized, status if [ 401, 403 ].include?(status)
      raise Error::InvalidRequest.new("row_missing", status) if update && status.between?(400, 499) && refusal_code(response, update: true) == "row_missing"
      raise Error::NotFound if status == 404
      raise Error::InvalidRequest.new(refusal_code(response), status) if status.between?(400, 499)
      raise Error::ServerError.new(status: status) if status.between?(500, 599)

      raise Error::ServerError.new(code: "unexpected_status", status: status)
    end

    def retry_after(response)
      Integer(response["Retry-After"].to_s, 10, exception: false)&.clamp(1, MAX_RETRY_AFTER)
    end

    # Airtable's error type, mapped to our own codes. Its message is never read: it can quote a value.
    def refusal_code(response, update: false)
      error = parse(response)&.fetch("error", nil)
      type = error.is_a?(Hash) ? error["type"] : error
      case type.to_s
      when "UNKNOWN_FIELD_NAME" then "unknown_field"
      when "INVALID_VALUE_FOR_COLUMN" then "invalid_value"
      when "ROW_DOES_NOT_EXIST", "MODEL_ID_NOT_FOUND" then update ? "row_missing" : "invalid_request" # an update named a row that is not there
      else "invalid_request"
      end
    end

    def records_in(response)
      records = parse(response)&.fetch("records", nil)
      raise Error::ServerError.new(code: "bad_response", status: 200) unless records.is_a?(Array) && records.all?(Hash)

      records
    end

    def parse(response)
      return nil if response.body.to_s.bytesize > MAX_BODY_BYTES

      parsed = JSON.parse(response.body.to_s)
      parsed if parsed.is_a?(Hash)
    rescue JSON::ParserError
      nil
    end
  end
end
