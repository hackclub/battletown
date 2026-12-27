require "socket"
require "json"
require "uri"

# A tiny in-process stand-in for mail.hackclub.com (Theseus), served over a real local socket so the real Net::HTTP code runs (timeouts, resets,
# status codes). Nothing in a test ever reaches the real Theseus. Example data only.
#
# It behaves like Theseus's batch letter queue (API::V1::LetterQueuesController#create_letter): POST /api/v1/letter_queues/:slug with the right
# bearer key makes a letter and answers 201 `{ id: "ltr!..." , ... }`; the same idempotency key a second time is a 400 `idempotency_error`; an address
# without a first name, line 1, city, state, postal code or country is a 422 `Validation failed` with `details`; a queue that is not one of `queues` is
# a 404; a wrong key a 403. Every request is recorded, and any other path or verb is a violation (`violations`) that the test helper fails on.
#
#   fake = FakeTheseus.new
#   fake.on_post { |request, fake| [ 503, { "error" => "down" } ] }   # the next POST is answered by the block, once: [status, body], :hang or :drop
#   fake.letters                                                      # the letters it made: [{ id:, queue:, body: }]
class FakeTheseus
  Request = Struct.new(:verb, :path, :headers, :body, keyword_init: true) do
    def json = @json ||= (JSON.parse(body) if body.present?)
  end

  KEY = "theseus-test-key-0123456789abcdef".freeze
  REQUIRED = %w[first_name line_1 city state postal_code country].freeze

  attr_reader :requests, :letters, :port
  attr_accessor :queues

  def initialize(queues: [ "battletown-free-stickers" ])
    @queues = queues
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @requests = []
    @letters = []
    @post_handlers = []
    @mutex = Mutex.new
    @running = true
    @thread = Thread.new { serve }
  end

  def url = "http://127.0.0.1:#{port}"

  def on_post(&block) = @post_handlers << block

  def posts = requests.select { |request| request.verb == "POST" }

  def violations = requests.reject { |request| request.verb == "POST" && request.path.match?(%r{\A/api/v1/letter_queues/[a-z0-9_-]+\z}) }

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
    request = Request.new(verb: verb, path: URI.parse(target.to_s).path, headers: headers, body: body)
    @mutex.synchronize { @requests << request }

    answer = respond(request)
    return sleep(5) if answer == :hang # the client's read timeout fires first
    return if answer == :drop

    status, payload = answer
    payload = payload.is_a?(String) ? payload : payload.to_json
    socket.write([ "HTTP/1.1 #{status} X", "Content-Type: application/json", "Content-Length: #{payload.bytesize}", "Connection: close" ].join("\r\n") + "\r\n\r\n" + payload)
  rescue Errno::EPIPE, Errno::ECONNRESET, IOError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def respond(request)
    handler = @mutex.synchronize { @post_handlers.shift }
    return handler.call(request, self) if handler
    return [ 403, { "error" => "not_authorized" } ] unless request.headers["authorization"] == "Bearer #{KEY}"

    queue = request.path[%r{\A/api/v1/letter_queues/([a-z0-9_-]+)\z}, 1]
    return [ 404, { "error" => "Queue not found" } ] unless request.verb == "POST" && queues.include?(queue)

    create(request, queue)
  end

  def create(request, queue)
    body = request.json || {}
    @mutex.synchronize do
      return [ 400, { "error" => "idempotency_error", "messages" => [ "a record by that idempotency key already exists!" ] } ] if @letters.any? { |letter| letter[:body]["idempotency_key"] == body["idempotency_key"] }

      missing = REQUIRED.reject { |field| body.dig("address", field).present? }
      return [ 422, { "error" => "Validation failed", "details" => missing.map { |field| "#{field.humanize} can't be blank" } } ] if missing.any?

      id = "ltr!fake#{(@letters.size + 1).to_s.rjust(4, '0')}"
      @letters << { id: id, queue: queue, body: body }
      [ 201, { "id" => id, "status" => "queued", "address" => body["address"], "metadata" => body["metadata"] || {} } ]
    end
  end
end
