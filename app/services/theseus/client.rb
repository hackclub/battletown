require "net/http"
require "json"

module Theseus
  # The whole of Battletown's contact with Theseus (Hack Club's mail service): it can queue ONE letter in ONE batch queue, and nothing else. No
  # read, no update, no delete. It follows Stardance (`TheseusService.create_letter_v1`): POST /api/v1/letter_queues/:queue with the recipient's
  # address and an idempotency key, answered 201 with the letter's public id ("ltr!...").
  #
  #   Theseus::Client.new.create_letter(queue: "battletown-free-stickers", address: { first_name: "Pat", ... }, idempotency_key: "...")
  #   # => "ltr!abc123"
  #
  # The key comes from ENV["THESEUS_API_KEY"] at construction, goes only into the Authorization header and is never logged, returned, or put in an
  # error. The address goes only into the request body. Nothing is retried here: the caller can always retry the same order, because the
  # idempotency key makes Theseus answer a second try with `Error::Duplicate` instead of making a second letter.
  #
  #   THESEUS_API_KEY  a Theseus API key allowed to post to the queue (a secret; unset: the batch button is off)
  #   THESEUS_QUEUE    the batch queue's slug (default "battletown-free-stickers"; the queue is made in Theseus's back office)
  #   THESEUS_URL      the base URL (default https://mail.hackclub.com; plain http only for loopback, which the tests use)
  # A bad queue or URL is a Theseus::Error::Misconfigured (never an ArgumentError), so the batch can say so instead of failing with a 500.
  class Client
    DEFAULT_URL = "https://mail.hackclub.com".freeze
    DEFAULT_QUEUE = "battletown-free-stickers".freeze
    QUEUE_SLUG = /\A[a-z0-9][a-z0-9_-]{0,60}\z/
    LOOPBACK = %w[127.0.0.1 ::1 localhost].freeze
    MAX_BODY_BYTES = 200_000
    # Raised before a connection exists: nothing was sent.
    CONNECT_ERRORS = [ SocketError, SystemCallError, Net::OpenTimeout, OpenSSL::SSL::SSLError, IOError ].freeze
    # Raised after the request was written: it may have landed.
    TRANSPORT_ERRORS = [ EOFError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError ].freeze

    # Stripped: a key pasted with a trailing newline would make Net::HTTP refuse the header on every call.
    def self.env_key = ENV["THESEUS_API_KEY"].to_s.strip.presence

    # Why the button cannot work on this server, in words for staff, or nil when it can: no key, a queue name that is not a slug, a URL that is not https.
    def self.problem
      return "THESEUS_API_KEY is missing" unless env_key
      return "THESEUS_QUEUE is not a queue name (lower case letters, digits, - and _)" unless queue.match?(QUEUE_SLUG)

      "THESEUS_URL must be an https address" unless url_ok?(base_url)
    end

    def self.configured? = problem.nil?

    def self.url_ok?(url)
      uri = URI.parse(url.to_s.chomp("/"))
      uri.is_a?(URI::HTTPS) || (uri.is_a?(URI::HTTP) && LOOPBACK.include?(uri.host))
    rescue URI::InvalidURIError
      false
    end

    def self.queue = ENV["THESEUS_QUEUE"].to_s.strip.presence || DEFAULT_QUEUE

    def self.base_url = ENV["THESEUS_URL"].to_s.strip.presence || DEFAULT_URL

    def initialize(url: self.class.base_url, api_key: self.class.env_key, open_timeout: 5, read_timeout: 15)
      raise Error::Misconfigured, "THESEUS_URL must be an https address" unless self.class.url_ok?(url)

      @uri = URI.parse(url.to_s.chomp("/"))

      @api_key = api_key.to_s.strip.presence
      @open_timeout = open_timeout
      @read_timeout = read_timeout
    end

    def inspect = "#<#{self.class.name} #{@uri.host}>"

    # Queues one letter and returns its public id. `address` is { first_name:, last_name:, line_1:, line_2:, city:, state:, postal_code:, country: }
    # (country as an ISO code is fine: Theseus normalises it). `recipient_email` and `metadata` are optional.
    def create_letter(queue:, address:, idempotency_key:, recipient_email: nil, metadata: nil)
      raise Error::Misconfigured, "THESEUS_QUEUE is not a queue name (lower case letters, digits, - and _)" unless queue.to_s.match?(QUEUE_SLUG)
      raise ArgumentError, "an idempotency key is required" if idempotency_key.blank?
      raise Error::NotConfigured unless @api_key

      body = { address: address, idempotency_key: idempotency_key }
      body[:recipient_email] = recipient_email if recipient_email.present?
      body[:metadata] = metadata if metadata.present?

      request = Net::HTTP::Post.new("/api/v1/letter_queues/#{queue}")
      request["Authorization"] = "Bearer #{@api_key}"
      request["Accept"] = "application/json"
      request["Content-Type"] = "application/json"
      request.body = body.to_json
      letter_id(interpret(perform(request)))
    end

    private

    def perform(request)
      http = Net::HTTP.new(@uri.host, @uri.port)
      http.use_ssl = @uri.is_a?(URI::HTTPS)
      http.open_timeout = @open_timeout
      http.read_timeout = @read_timeout
      http.write_timeout = @read_timeout
      begin
        http.start
      rescue *CONNECT_ERRORS
        raise Error::Unavailable.new("connection_failed")
      end
      begin
        http.request(request)
      rescue Net::ReadTimeout, Net::WriteTimeout
        raise Error::Unavailable.new("timeout", ambiguous: true)
      rescue *TRANSPORT_ERRORS
        raise Error::Unavailable.new("connection_lost", ambiguous: true)
      end
    ensure
      http.finish if http&.started?
    end

    def interpret(response)
      status = response.code.to_i
      return response if status.between?(200, 299)
      raise Error::Unauthorized, status if [ 401, 403 ].include?(status)
      raise Error::QueueNotFound if status == 404
      raise Error::Unavailable.new("server_error", status: status, ambiguous: true) if status >= 500

      parsed = parse(response)
      raise Error::Duplicate, status if parsed.is_a?(Hash) && parsed["error"] == "idempotency_error"

      raise Error::Refused.new(status, refusal_reason(parsed)) if status.between?(400, 499)

      raise Error::Unavailable.new("unexpected_status", status: status, ambiguous: true)
    end

    def letter_id(response)
      id = parse(response)&.fetch("id", nil)
      return id if id.is_a?(String) && id.match?(/\A[\w!.-]{1,64}\z/)

      # Answered success but without a letter id we can read: the letter may well exist, so this is the doubtful case.
      raise Error::Unavailable.new("unreadable_answer", status: response.code.to_i, ambiguous: true)
    end

    def parse(response)
      return nil if response.body.to_s.bytesize > MAX_BODY_BYTES

      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      nil
    end

    # Theseus's own words for a refusal: the letter queue answers `{ error: "Validation failed", details: ["State can't be blank"] }` (422), the rest
    # of its API `{ error: "validation_error", messages: [...] }` (400), and an address it cannot read `{ error: "couldn't figure out country name ..." }`.
    def refusal_reason(parsed)
      return nil unless parsed.is_a?(Hash)

      details = (Array(parsed["details"]) + Array(parsed["messages"])).grep(String)
      (details.presence || [ parsed["error"] ].grep(String)).join("; ")
    end
  end
end
