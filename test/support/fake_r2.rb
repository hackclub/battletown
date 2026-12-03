require "socket"
require "digest"
require "uri"
require "cgi"
require "time"

# A tiny in-process stand-in for Cloudflare R2 (path-style S3 over plain HTTP on 127.0.0.1), served on a real local socket so the real AWS SDK code
# runs against it (timeouts, resets, retries, XML). NOTHING in a test ever reaches the real R2 or any real host: the app only accepts a loopback
# R2_ENDPOINT in the test environment, and NoRealNetwork stops any other connection. Example data only.
#
# What it speaks, for ONE bucket: PUT /<bucket>/<key>, GET, HEAD, DELETE, and GET /<bucket>?list-type=2 (prefix, max-keys, continuation-token).
# The signature is NOT verified (only that an AWS4-HMAC-SHA256 Authorization header names the test key id, the "auto" region and "s3"). Anything
# else is answered 501 and recorded as a violation, and so is a request that uses a feature R2 rejects (the SDK's newer default CRC checksums and
# aws-chunked bodies), which is how a regression of the client's `when_required` settings turns a test red.
#
#   fake = FakeR2.new(bucket: "test-bucket", key_id: "TESTKEYID0123456789")
#   fake.objects        # key => { body:, content_type:, metadata:, last_modified: }
#   fake.put_directly("images/ship/<uuid>.webp", bytes, last_modified: 2.days.ago)
#   fake.fail(:put, status: 500, times: 1)       # the next PUT answers 500 InternalError; also status: 503 (SlowDown), 403 (AccessDenied) ...
#   fake.fail_all(:get, status: 503)              # every GET, until clear_failures
#   fake.timeout(:get)                            # accepts and never answers (shorten the client's read timeout)
#   fake.slow(:put, 0.4)                          # waits before answering
#   fake.drop(:put, after_store: true)            # stores the object, then closes the socket without answering
#   fake.corrupt(:get)                            # answers a body one byte longer than the object (a wrong size, a valid response)
#   fake.corrupt(:put)                            # stores the object but answers with the ETag of other bytes
#   fake.hang_after_headers(:get)                 # sends the headers, then stalls
class FakeR2
  Request = Struct.new(:verb, :path, :query, :headers, :body_size, :at, keyword_init: true)
  Rule = Struct.new(:verb, :action, :options, :times, keyword_init: true)

  attr_reader :requests, :port, :bucket, :key_id, :violations

  def initialize(bucket: "test-bucket", key_id: "TESTKEYID0123456789", port: 0)
    @bucket = bucket
    @key_id = key_id
    @server = TCPServer.new("127.0.0.1", port)
    @port = @server.addr[1]
    @objects = {}
    @requests = []
    @violations = []
    @rules = []
    @sockets = []
    @mutex = Mutex.new
    @running = true
    @thread = Thread.new { serve }
  end

  def url = "http://127.0.0.1:#{port}"

  # --- introspection ---------------------------------------------------------------------------------------------------------------------------

  def objects = @mutex.synchronize { @objects.transform_values(&:dup) }
  def keys = @mutex.synchronize { @objects.keys.sort }
  def requests_for(verb) = @mutex.synchronize { @requests.select { |request| request.verb == verb.to_s.upcase } }
  def counts = @mutex.synchronize { @requests.group_by(&:verb).transform_values(&:size) }
  def request_count = @mutex.synchronize { @requests.size }

  def put_directly(key, body, last_modified: Time.current, content_type: "image/webp", metadata: {})
    @mutex.synchronize { @objects[key] = { body: body.b, content_type: content_type, metadata: metadata, last_modified: last_modified.utc } }
  end

  def delete_directly(key) = @mutex.synchronize { @objects.delete(key) }

  # Forgets the objects, the requests and the failure rules.
  def reset!
    @mutex.synchronize do
      @objects.clear
      @requests.clear
      @violations.clear
      @rules.clear
    end
  end

  # --- failure injection (rules are used in the order they were added; one that is used up goes away) ------------------------------------------

  def fail(verb, status: 500, times: 1) = rule(verb, :fail, times, status: status)
  def fail_all(verb, status: 500) = rule(verb, :fail, nil, status: status)
  def timeout(verb, times: 1) = rule(verb, :timeout, times)
  def slow(verb, seconds, times: nil) = rule(verb, :slow, times, seconds: seconds)
  def drop(verb, after_store: false, times: 1) = rule(verb, :drop, times, after_store: after_store)
  def corrupt(verb, times: 1) = rule(verb, :corrupt, times)
  def hang_after_headers(verb, times: 1) = rule(verb, :hang_after_headers, times)
  def clear_failures = @mutex.synchronize { @rules.clear }

  def stop
    @running = false
    @server.close unless @server.closed?
    @mutex.synchronize { @sockets.each { |socket| socket.close unless socket.closed? } }
    @thread.kill
  end

  ERROR_CODES = { 400 => "InvalidRequest", 403 => "AccessDenied", 404 => "NoSuchKey", 429 => "SlowDown", 500 => "InternalError", 503 => "SlowDown" }.freeze

  private

  def rule(verb, action, times, **options)
    @mutex.synchronize { @rules << Rule.new(verb: verb.to_s.upcase, action: action, options: options, times: times) }
    self
  end

  def take_rule(verb)
    @mutex.synchronize do
      found = @rules.find { |rule| rule.verb == verb }
      next unless found

      if found.times
        found.times -= 1
        @rules.delete(found) if found.times <= 0
      end
      found
    end
  end

  def serve
    while @running
      client = @server.accept
      @mutex.synchronize { @sockets << client }
      Thread.new(client) { |socket| handle(socket) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def handle(socket)
    verb, target, = socket.gets.to_s.split(" ")
    return if verb.nil?

    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.chomp.split(": ", 2)
      headers[name.downcase] = value
    end
    socket.write("HTTP/1.1 100 Continue\r\n\r\n") if headers["expect"].to_s.casecmp?("100-continue")
    body = read_body(socket, headers)
    uri = URI.parse(target.to_s)
    request = Request.new(verb: verb, path: CGI.unescape(uri.path), query: Rack::Utils.parse_query(uri.query.to_s), headers: headers, body_size: body.bytesize,
                          at: Process.clock_gettime(Process::CLOCK_MONOTONIC))
    @mutex.synchronize { @requests << request }
    respond(socket, request, body)
  rescue Errno::EPIPE, Errno::ECONNRESET, IOError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def read_body(socket, headers)
    if headers["transfer-encoding"].to_s.casecmp?("chunked")
      body = String.new(encoding: Encoding::BINARY)
      while (size = socket.gets.to_s.to_i(16)).positive?
        body << socket.read(size)
        socket.read(2)
      end
      socket.gets
      body
    elsif headers["content-length"]
      socket.read(headers["content-length"].to_i).to_s.b
    else
      "".b
    end
  end

  def respond(socket, request, body)
    return reply(socket, 403, error_xml("AccessDenied")) unless authorized?(request)

    if (problem = unsupported(request))
      @mutex.synchronize { @violations << "#{request.verb} #{request.path}: #{problem}" }
      return reply(socket, 400, error_xml("InvalidRequest", problem))
    end

    bucket_name, key = request.path.delete_prefix("/").split("/", 2)
    return reply(socket, 404, error_xml("NoSuchBucket")) unless bucket_name == bucket

    rule = take_rule(request.verb)
    return if rule && apply_rule(socket, rule, request, key, body) == :handled

    corrupt = rule&.action == :corrupt
    hang = rule&.action == :hang_after_headers
    case request.verb
    when "PUT" then put(socket, key, body, request, corrupt: corrupt)
    when "GET" then key.blank? ? list(socket, request) : get(socket, key, corrupt: corrupt, hang: hang)
    when "HEAD" then head(socket, key)
    when "DELETE" then delete(socket, key)
    else violation(socket, request, "unsupported verb")
    end
  end

  # What a rule does before (or instead of) the normal answer. Returns :handled when the answer is already sent.
  def apply_rule(socket, rule, request, key, body)
    case rule.action
    when :fail
      status = rule.options.fetch(:status)
      reply(socket, status, error_xml(ERROR_CODES.fetch(status, "InternalError")))
      :handled
    when :timeout
      sleep(30)
      :handled
    when :slow
      sleep(rule.options.fetch(:seconds))
      nil
    when :drop
      store(key, body, request) if rule.options[:after_store] && request.verb == "PUT"
      :handled # the socket is closed without a word
    end
  end

  def authorized?(request)
    request.headers["authorization"].to_s.match?(%r{\AAWS4-HMAC-SHA256 Credential=#{Regexp.escape(key_id)}/\d{8}/auto/s3/aws4_request,})
  end

  # What R2 rejects and the client must therefore never send.
  def unsupported(request)
    headers = request.headers
    return "x-amz-sdk-checksum-algorithm" if headers.key?("x-amz-sdk-checksum-algorithm")
    return "x-amz-trailer" if headers.key?("x-amz-trailer")
    return "aws-chunked" if headers["content-encoding"].to_s.include?("aws-chunked")
    return "streaming payload" if headers["x-amz-content-sha256"].to_s.start_with?("STREAMING-")
    return "x-amz-checksum" if headers.keys.any? { |name| name.start_with?("x-amz-checksum-") }

    nil
  end

  def put(socket, key, body, request, corrupt: false)
    return violation(socket, request, "empty key") if key.blank?

    etag = store(key, body, request)
    etag = Digest::MD5.hexdigest(body + "X".b) if corrupt # stored correctly, but answered with the ETag of other bytes
    reply(socket, 200, "", { "ETag" => "\"#{etag}\"" })
  end

  def store(key, body, request)
    metadata = request.headers.select { |name, _| name.start_with?("x-amz-meta-") }.transform_keys { |name| name.delete_prefix("x-amz-meta-") }
    put_directly(key, body, content_type: request.headers["content-type"] || "binary/octet-stream", metadata: metadata)
    Digest::MD5.hexdigest(body)
  end

  def get(socket, key, corrupt:, hang:)
    object = @mutex.synchronize { @objects[key] }
    return reply(socket, 404, error_xml("NoSuchKey")) unless object

    body = corrupt ? object[:body] + "X".b : object[:body]
    return reply(socket, 200, body, object_headers(object).merge("Content-Length" => body.bytesize.to_s), hang: true) if hang

    reply(socket, 200, body, object_headers(object))
  end

  def head(socket, key)
    object = @mutex.synchronize { @objects[key] }
    return reply(socket, 404, "", {}, content_length: 0) unless object

    reply(socket, 200, "", object_headers(object), send_body: false, content_length: object[:body].bytesize)
  end

  def delete(socket, key)
    @mutex.synchronize { @objects.delete(key) }
    reply(socket, 204, "")
  end

  def list(socket, request)
    query = request.query
    prefix = query["prefix"].to_s
    max = [ (query["max-keys"] || 1000).to_i, 1000 ].min
    after = query["continuation-token"].to_s.delete_prefix("token:")
    matching = @mutex.synchronize { @objects.select { |key, _| key.start_with?(prefix) && (after.empty? || key > after) } }.sort.first(max + 1)
    page = matching.first(max)
    truncated = matching.size > max
    contents = page.map do |key, object|
      "<Contents><Key>#{CGI.escapeHTML(key)}</Key><LastModified>#{object[:last_modified].iso8601(3)}</LastModified><ETag>\"#{Digest::MD5.hexdigest(object[:body])}\"</ETag>" \
        "<Size>#{object[:body].bytesize}</Size><StorageClass>STANDARD</StorageClass></Contents>"
    end
    xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Name>#{bucket}</Name>" \
          "<Prefix>#{CGI.escapeHTML(prefix)}</Prefix><KeyCount>#{page.size}</KeyCount><MaxKeys>#{max}</MaxKeys><IsTruncated>#{truncated}</IsTruncated>" \
          "#{"<NextContinuationToken>token:#{CGI.escapeHTML(page.last.first)}</NextContinuationToken>" if truncated}#{contents.join}</ListBucketResult>"
    reply(socket, 200, xml, { "Content-Type" => "application/xml" })
  end

  def object_headers(object)
    headers = { "Content-Type" => object[:content_type], "ETag" => "\"#{Digest::MD5.hexdigest(object[:body])}\"", "Last-Modified" => object[:last_modified].httpdate }
    object[:metadata].each { |name, value| headers["x-amz-meta-#{name}"] = value }
    headers
  end

  def violation(socket, request, why)
    @mutex.synchronize { @violations << "#{request.verb} #{request.path}: #{why}" }
    reply(socket, 501, error_xml("NotImplemented"))
  end

  def error_xml(code, message = code) = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Error><Code>#{code}</Code><Message>#{CGI.escapeHTML(message)}</Message></Error>"

  REASONS = { 100 => "Continue", 200 => "OK", 204 => "No Content", 400 => "Bad Request", 403 => "Forbidden", 404 => "Not Found", 429 => "Too Many Requests",
              500 => "Internal Server Error", 501 => "Not Implemented", 503 => "Service Unavailable" }.freeze

  def reply(socket, status, body, extra = {}, send_body: true, content_length: nil, hang: false)
    head = [ "HTTP/1.1 #{status} #{REASONS.fetch(status, 'X')}", "Connection: close" ]
    head << "Content-Type: application/xml" if body.start_with?("<?xml") && !extra.key?("Content-Type")
    extra.each { |name, value| head << "#{name}: #{value}" }
    head << "Content-Length: #{content_length || body.bytesize}" unless extra.key?("Content-Length")
    socket.write(head.join("\r\n") + "\r\n\r\n")
    return sleep(30) if hang # the headers promised a body that never comes

    socket.write(body) if send_body
  end
end
