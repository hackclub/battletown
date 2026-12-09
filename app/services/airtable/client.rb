require "net/http"
require "json"

module Airtable
  # The whole of Battletown's contact with Airtable, and deliberately small: it can CREATE rows in one table and READ rows back. There is no
  # update, upsert, delete or schema method here, and `request` refuses every verb but GET and POST and every path but the records path of the
  # table its config names: the NPS table of the Unified YSWS Projects DB (Airtable::Config), Battletown's own submission table
  # (Airtable::SubmissionConfig), or the Unified "Approved Projects" table for a read (Airtable::UnifiedLookupConfig, which is read only: a create
  # with it is refused). We do not change what is in a base, only add rows. test/services/airtable/create_only_test.rb fails if anything in app/
  # or lib/ grows another way to write.
  #
  #   client = Airtable::Client.new
  #   client.create_records([ { "fldScore" => 9 } ])   # => [ "recXXXXXXXXXXXXXX" ] (ids, in the order sent)
  #   client.find_by_marker("bt-nps-3f9a1c2b7d4e8a60") # => "recXXXXXXXXXXXXXX" or nil (NPS rows)
  #   Airtable::Client.new(config: Airtable::SubmissionConfig.current).find_by_field_value(:ship_id, "ship-42") # => [ "rec..." ] (exact key)
  #   Airtable::Client.new(config: Airtable::UnifiedLookupConfig.current).find_by_code_url("github.com/someone/game")
  #                                                    # => [ { "id" => "rec...", "fields" => { "fld..." => ... } } ] (read only)
  #
  # This app only ever CREATES rows (NPS answers, approved ships) plus those read-only look-ups, and never uses the token for anything else:
  # the token is shared with other uses outside this app (ENV["AIRTABLE_TOKEN"], the one and only name it is read from).
  #
  # The token comes from ENV["AIRTABLE_TOKEN"] at construction, goes only into the Authorization header, and
  # is never logged, returned, or put in an error: this class logs nothing, errors are Airtable::Error with a short code, and `inspect` hides it.
  # Calls pace themselves (Airtable::Pacer). Nothing is retried here: the caller knows whether a retry is safe (see Nps::AirtablePush).
  class Client
    VERBS = %w[GET POST].freeze
    MAX_BODY_BYTES = 1_000_000
    MAX_RETRY_AFTER = 3600
    RECORD_ID = /\Arec[A-Za-z0-9]{14}\z/
    MARKER = /\A[a-z0-9-]{1,40}\z/
    # A normalised code URL ("github.com/owner/repo", "gitlab.com/group/sub/repo", "git.sr.ht/~user/repo"): it goes inside a formula's quotes, so only characters that cannot end it.
    CODE_KEY = %r{\A[a-z0-9][a-z0-9./_~-]{7,250}\z}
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

    # The one place a request leaves this class. Anything but a create or a read of the configured table's records path (or, for the
    # read-only import, the path it names) is refused before the network.
    def send_request(verb, body: nil, query: nil, path: @config.records_path)
      raise ArgumentError, "Airtable::Client only creates and reads" unless VERBS.include?(verb)
      raise ArgumentError, "this config is read only" if verb == "POST" && read_only?
      raise Error::NoToken unless @token

      @pacer.wait!
      request = (verb == "POST" ? Net::HTTP::Post : Net::HTTP::Get).new(query ? "#{path}?#{query}" : path)
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/json"
      if body
        request["Content-Type"] = "application/json"
        request.body = body
      end
      interpret(perform(request))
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

    def interpret(response)
      status = response.code.to_i
      return response if status == 200
      raise Error::RateLimited, retry_after(response) if status == 429
      raise Error::Unauthorized, status if [ 401, 403 ].include?(status)
      raise Error::NotFound if status == 404
      raise Error::InvalidRequest.new(refusal_code(response), status) if status.between?(400, 499)
      raise Error::ServerError.new(status: status) if status.between?(500, 599)

      raise Error::ServerError.new(code: "unexpected_status", status: status)
    end

    def retry_after(response)
      Integer(response["Retry-After"].to_s, 10, exception: false)&.clamp(1, MAX_RETRY_AFTER)
    end

    # Airtable's error type, mapped to our own codes. Its message is never read: it can quote a value.
    def refusal_code(response)
      error = parse(response)&.fetch("error", nil)
      type = error.is_a?(Hash) ? error["type"] : error
      case type.to_s
      when "UNKNOWN_FIELD_NAME" then "unknown_field"
      when "INVALID_VALUE_FOR_COLUMN" then "invalid_value"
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
