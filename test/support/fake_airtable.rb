require "socket"
require "json"
require "uri"

# A tiny in-process stand-in for api.airtable.com, served over a real local socket so the real Net::HTTP code runs (timeouts, resets,
# status codes). No network beyond 127.0.0.1: NOTHING in a test ever reaches the real Airtable. Example data only.
#
# It behaves like the NPS table: a POST to the records path creates rows (up to 10, each with only fields the table has), a PATCH there
# changes the sent fields of rows it names by id (and leaves the rest), a GET with a FIND(...) filter reads them back, and it answers 401
# without the right token. It records every request, and anything that is not a POST, PATCH or GET on the NPS records path is a violation
# (`violations`), which AirtableStubHelper fails the test on; PATCH is a violation with any other config but the Loops users table's, which is ONLY
# ever PATCHed (an upsert matched on Email, `upserts`): a POST or GET there is a violation. Given an
# Airtable::UnifiedConfig it behaves like the Approved Projects table instead: the GET is the code URL lookup, the POST to its listRecords path is
# the search with a formula in the body (Airtable::Client#search_unified: code URL, playable link or email, in any mix), and `seed` puts in rows that
# are already there (another program's). Nothing else is allowed there.
#
#   fake = FakeAirtable.new(config)
#   fake.on_post { |request, fake| [ 429, { "error" => "RATE_LIMIT_REACHED" }, { "Retry-After" => "7" } ] }
#   fake.on_post { |request, fake| fake.store(request); :hang }     # stores the row, then never answers (a read timeout)
#   fake.rows                       # what the table holds: [{ id:, fields: }]
#   fake.creates, fake.lookups      # the POST and GET requests
#   fake.updates                    # the PATCH requests
class FakeAirtable
  Request = Struct.new(:verb, :path, :query, :headers, :body, :at, keyword_init: true) do
    def json = @json ||= (JSON.parse(body) if body.present?)
    def records = json.fetch("records")
  end

  TOKEN = "patTESTTOKEN.0123456789abcdef0123456789abcdef".freeze

  attr_reader :requests, :rows, :port, :config
  # A block that says which created record (its hash) Airtable refuses with INVALID_VALUE_FOR_COLUMN, refusing the whole request.
  attr_accessor :refuse_if

  def initialize(config)
    @config = config
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @requests = []
    @rows = []
    @counter = 0
    @post_handlers = []
    @get_handlers = []
    @patch_handlers = []
    @mutex = Mutex.new
    @running = true
    @thread = Thread.new { serve }
  end

  def url = "http://127.0.0.1:#{port}"

  # The next POST (or GET) is answered by the block, once. It gets (request, fake) and returns [status, body, extra_headers] or :hang or :drop.
  def on_post(&block) = @post_handlers << block
  def on_get(&block) = @get_handlers << block
  def on_patch(&block) = @patch_handlers << block

  def creates = requests.select { |request| request.verb == "POST" && request.path == config.records_path }

  # The searches a read-only config answered (POST to listRecords).
  def searches = requests.select { |request| request.verb == "POST" && request.path == search_path }
  def lookups = requests.select { |request| request.verb == "GET" }
  def updates = requests.select { |request| request.verb == "PATCH" }

  def violations
    requests.reject { |request| allowed?(request) }
  end

  def allowed?(request)
    return true if search?(request)

    allowed_verbs.include?(request.verb) && request.path == config.records_path
  end

  def read_only? = config.respond_to?(:read_only?) && config.read_only?

  def search_path = "#{config.records_path}/listRecords"

  # The one POST a read-only config may get: the search.
  def search?(request) = read_only? && request.verb == "POST" && request.path == search_path

  # A read-only config (the Unified lookup) may only be read; only the NPS table (Airtable::Config) may be updated.
  def allowed_verbs
    return %w[GET] if config.respond_to?(:read_only?) && config.read_only?
    return %w[PATCH] if loops_table? # the Loops users table is only ever upserted into: no create, no read

    config.instance_of?(Airtable::Config) ? %w[GET POST PATCH] : %w[GET POST]
  end

  def loops_table? = config.instance_of?(Airtable::LoopsConfig)

  # The PATCH requests that upserted (the Loops users table).
  def upserts = updates

  # A row that is already in the table (another program's, say), as a hash of field id => value. Returns its id.
  def seed(fields)
    @mutex.synchronize do
      @counter += 1
      id = "rec#{@counter.to_s.rjust(14, '0')}"
      @rows << { id: id, fields: fields }
      id
    end
  end

  # Stores the rows of a create request, as Airtable would, and returns their ids.
  def store(request)
    request.records.map do |record|
      @mutex.synchronize do
        @counter += 1
        id = "rec#{@counter.to_s.rjust(14, '0')}"
        @rows << { id: id, fields: record.fetch("fields") }
        id
      end
    end
  end

  def stop
    @running = false
    @server.close
    @thread.kill
  end

  private

  def serve
    while @running
      client = @server.accept
      Thread.new(client) { |socket| handle(socket) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def handle(socket)
    verb, target, = socket.gets.to_s.split(" ")
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.chomp.split(": ", 2)
      headers[name.downcase] = value
    end
    body = headers["content-length"] ? socket.read(headers["content-length"].to_i) : ""
    uri = URI.parse(target.to_s)
    request = Request.new(verb: verb, path: uri.path, query: Rack::Utils.parse_nested_query(uri.query.to_s), headers: headers, body: body, at: Process.clock_gettime(Process::CLOCK_MONOTONIC))
    @mutex.synchronize { @requests << request }

    answer = respond(request)
    return sleep(5) if answer == :hang # the client's read timeout fires first; this thread is cleaned up with the socket
    return if answer == :drop

    status, payload, extra = answer
    payload = payload.is_a?(String) ? payload : payload.to_json
    head = [ "HTTP/1.1 #{status} X", "Content-Type: application/json", "Content-Length: #{payload.bytesize}", "Connection: close" ]
    (extra || {}).each { |name, value| head << "#{name}: #{value}" }
    socket.write(head.join("\r\n") + "\r\n\r\n" + payload)
  rescue Errno::EPIPE, Errno::ECONNRESET, IOError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def respond(request)
    return [ 405, { "error" => "METHOD_NOT_ALLOWED" } ] unless allowed?(request)

    handlers = { "POST" => @post_handlers, "PATCH" => @patch_handlers }.fetch(request.verb, @get_handlers)
    handler = @mutex.synchronize { handlers.shift }
    return handler.call(request, self) if handler
    return [ 401, { "error" => { "type" => "AUTHENTICATION_REQUIRED" } } ] unless request.headers["authorization"] == "Bearer #{TOKEN}"

    return search(request) if search?(request)

    { "POST" => :create, "PATCH" => (loops_table? ? :upsert : :update) }.fetch(request.verb, :lookup).then { |action| send(action, request) }
  end

  # The Loops users table: Airtable's upsert. Rows are matched on the merge field (Email, any letter case), a match has the sent fields changed and
  # keeps the rest, no match makes a new row. As the real API does, a request that names the same merge value twice is refused, as is a merge field
  # that is not the table's Email, and a field the table does not have.
  def upsert(request)
    records = request.json&.fetch("records", nil)
    merge_on = request.json&.dig("performUpsert", "fieldsToMergeOn")
    return [ 422, { "error" => { "type" => "INVALID_REQUEST_BODY" } } ] unless records.is_a?(Array) && records.size.between?(1, 10) && merge_on == [ config.field(:email) ]

    unknown = records.flat_map { |record| record.fetch("fields").keys } - config.fields.values
    return [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME", "message" => "Unknown field name: #{unknown.first}" } } ] if unknown.any?

    keys = records.map { |record| record.fetch("fields")[config.field(:email)].to_s.strip.downcase }
    return [ 422, { "error" => { "type" => "INVALID_REQUEST_BODY" } } ] if keys.any?(&:empty?) || keys.uniq.size != keys.size
    return [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "bad value" } } ] if refuse_if && records.any? { |record| refuse_if.call(record["fields"]) }

    ids = records.zip(keys).map do |record, key|
      @mutex.synchronize do
        row = @rows.find { |candidate| candidate[:fields][config.field(:email)].to_s.strip.downcase == key }
        if row
          row[:fields] = row[:fields].merge(record.fetch("fields"))
        else
          @counter += 1
          row = { id: "rec#{@counter.to_s.rjust(14, '0')}", fields: record.fetch("fields") }
          @rows << row
        end
        row[:id]
      end
    end
    [ 200, { "records" => ids.map { |id| { "id" => id, "createdTime" => "2026-12-11T12:00:00.000Z", "fields" => {} } } } ]
  end

  # Changes the sent fields of the named rows, all or none, as Airtable's PATCH does. A row that is not in the table refuses the request.
  def update(request)
    records = request.json&.fetch("records", nil)
    return [ 422, { "error" => { "type" => "INVALID_REQUEST_BODY" } } ] unless records.is_a?(Array) && records.size.between?(1, 10)

    unknown = records.flat_map { |record| record.fetch("fields").keys } - config.fields.values
    return [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME", "message" => "Unknown field name: #{unknown.first}" } } ] if unknown.any?

    @mutex.synchronize do
      found = records.map { |record| @rows.find { |row| row[:id] == record["id"] } }
      return [ 422, { "error" => { "type" => "ROW_DOES_NOT_EXIST", "message" => "Record ID does not exist" } } ] if found.any?(&:nil?)

      records.zip(found) { |record, row| row[:fields] = row[:fields].merge(record.fetch("fields")) }
    end
    [ 200, { "records" => records.map { |record| { "id" => record["id"], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => {} } } } ]
  end

  def create(request)
    records = request.json&.fetch("records", nil)
    return [ 422, { "error" => { "type" => "INVALID_REQUEST_BODY" } } ] unless records.is_a?(Array) && records.size.between?(1, 10)

    unknown = records.flat_map { |record| record.fetch("fields").keys } - config.fields.values
    return [ 422, { "error" => { "type" => "UNKNOWN_FIELD_NAME", "message" => "Unknown field name: #{unknown.first}" } } ] if unknown.any?

    return [ 422, { "error" => { "type" => "INVALID_VALUE_FOR_COLUMN", "message" => "bad value" } } ] if refuse_if && records.any? { |record| refuse_if.call(record["fields"]) }

    ids = store(request)
    [ 200, { "records" => ids.map { |id| { "id" => id, "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => {} } } } ]
  end

  def lookup(request)
    return code_url_lookup(request) if config.respond_to?(:code_url_field_name)
    return program_rows(request) if request.query["filterByFormula"].to_s.match?(PROGRAM_ROWS)
    return exact_lookup(request) if request.query["filterByFormula"].to_s.match?(EXACT)
    return text_lookup(request) if request.query["filterByFormula"].to_s.match?(CONTAINS)

    wanted = request.query["filterByFormula"].to_s[/FIND\("([^"]+)"/, 1]
    marker_id = config.field(:marker)
    found = @rows.select { |row| row[:fields][marker_id].to_s.include?(wanted.to_s) }.first(1)
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => { marker_id => row[:fields][marker_id] } } } } ]
  end

  EXACT = /\A\{(fld[A-Za-z0-9]{14})\} = "((?:[^"\\]|\\.)*)"\z/

  # The NPS table read back for /admin/nps: FIND("Battletown", ARRAYJOIN({fldProgram})). A row is the program's when its link field holds the
  # program's record id (the fake does not know names); only the fields[] asked for come back, in one page.
  PROGRAM_ROWS = /\AFIND\("[^"]+", ARRAYJOIN\(\{(fld[A-Za-z0-9]{14})\}\)\)\z/

  def program_rows(request)
    field = request.query["filterByFormula"].to_s.match(PROGRAM_ROWS)[1]
    wanted = Array(request.query["fields"])
    found = @rows.select { |row| Array(row[:fields][field]).include?(config.program_record_id) }
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => row[:fields].slice(*wanted) } } } ]
  end

  CONTAINS = /\AFIND\("([a-z0-9-]+)", \{(fld[A-Za-z0-9]{14})\}\)\z/

  # The submission table without a Ship ID column: FIND("marker", {fldID}) (the reference sentence in Additional Justification), at most maxRecords rows.
  def text_lookup(request)
    marker, field = request.query["filterByFormula"].to_s.match(CONTAINS).captures
    found = @rows.select { |row| row[:fields][field].to_s.include?(marker) }
    found = found.first(request.query["maxRecords"].to_i) if request.query["maxRecords"].to_i.positive?
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => row[:fields].slice(*Array(request.query["fields"])) } } } ]
  end

  # The submission table: {fldID} = "value" (the exact "Battletown Ship ID" lookup), at most maxRecords rows, only the asked field back.
  def exact_lookup(request)
    field, value = request.query["filterByFormula"].to_s.match(EXACT).captures
    value = value.gsub(/\\(.)/, '\\1')
    found = @rows.select { |row| row[:fields][field] == value }
    found = found.first(request.query["maxRecords"].to_i) if request.query["maxRecords"].to_i.positive?
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => row[:fields].slice(*Array(request.query["fields"])) } } } ]
  end

  # The Approved Projects table's search: OR(FIND("key", LOWER({Code URL})), FIND("key", LOWER({Playable URL})), LOWER({Email}) = "email") in the JSON
  # body, any term may be missing, at most maxRecords rows, only the fields asked for, by id. A formula it does not understand is a 422, as Airtable's would be.
  def search(request)
    body = request.json
    formula = body.is_a?(Hash) ? body["filterByFormula"].to_s : ""
    names = { config.code_url_field_name => config.field(:code_url), config.playable_url_field_name => config.field(:playable_url), config.email_field_name => config.field(:email) }
    finds = formula.scan(/FIND\("([^"]+)", LOWER\(\{([^}]+)\}\)\)/)
    equals = formula.scan(/LOWER\(\{([^}]+)\}\) = "([^"]+)"/)
    return [ 422, { "error" => { "type" => "INVALID_FILTER_BY_FORMULA" } } ] unless formula.start_with?("OR(") && (finds + equals).any? && (finds.map(&:last) + equals.map(&:first)).all? { |name| names.key?(name) }
    return [ 422, { "error" => { "type" => "INVALID_REQUEST_BODY" } } ] unless body["returnFieldsByFieldId"] == true

    value = ->(row, name) { Array(row[:fields][names.fetch(name)]).join(" ").downcase }
    found = @rows.select do |row|
      finds.any? { |key, name| value.call(row, name).include?(key) } || equals.any? { |name, email| value.call(row, name) == email }
    end
    found = found.first(body["maxRecords"].to_i) if body["maxRecords"].to_i.positive?
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => row[:fields].slice(*Array(body["fields"])) } } } ]
  end

  # The Approved Projects table: FIND("key", LOWER({Code URL})), at most maxRecords rows, only the fields[] asked for (like the real API).
  def code_url_lookup(request)
    wanted = request.query["filterByFormula"].to_s[/FIND\("([^"]+)"/, 1].to_s
    code_id = config.field(:code_url)
    asked = Array(request.query["fields"])
    found = @rows.select { |row| row[:fields][code_id].to_s.downcase.include?(wanted) }
    found = found.first(request.query["maxRecords"].to_i) if request.query["maxRecords"].to_i.positive?
    [ 200, { "records" => found.map { |row| { "id" => row[:id], "createdTime" => "2026-12-02T12:00:00.000Z", "fields" => row[:fields].slice(*asked) } } } ]
  end
end
