module Theseus
  # What went wrong in a call to Theseus (Hack Club's mail service, mail.hackclub.com), as a short code and a fact about what Theseus may have
  # done. Never a request body, a header, an address or the API key, so an error is safe to log and to show to staff. `reason` is Theseus's own
  # validation wording ("State can't be blank"), cleaned and cut short; it names a field, never a value we sent, except a country it could not read.
  #
  # `ambiguous?` is true when the request may have reached Theseus and been acted on (the connection broke after it was written, or Theseus
  # answered 5xx). A retry is still safe: every letter carries an idempotency key, and a second POST with the same key is answered with
  # `Duplicate`, which the caller reads as "the letter is already there".
  class Error < StandardError
    CODE_FORMAT = /\A[a-z0-9_]{1,40}\z/
    REASON_MAX = 120

    attr_reader :code, :status, :reason

    def initialize(code, status: nil, reason: nil, ambiguous: false)
      raise ArgumentError, "error code #{code.inspect} must be a short snake_case code" unless code.to_s.match?(CODE_FORMAT)

      @code = code.to_s
      @status = status
      @reason = reason.to_s.gsub(/[[:cntrl:]]/, " ").squish.first(REASON_MAX).presence
      @ambiguous = ambiguous
      super("Theseus #{@code}#{" (#{status})" if status}#{": #{@reason}" if @reason}")
    end

    def ambiguous? = @ambiguous

    # No API key in the environment: nothing was sent.
    class NotConfigured < Error
      def initialize = super("not_configured")
    end

    # THESEUS_URL or THESEUS_QUEUE has a value the client will not use (plain http to a real host, a queue name that is not a slug): nothing was sent.
    class Misconfigured < Error
      def initialize(reason) = super("misconfigured", reason: reason)
    end

    # 401 or 403: the key is wrong, revoked, or may not post to this queue.
    class Unauthorized < Error
      def initialize(status) = super("unauthorized", status: status)
    end

    # 404: there is no queue with that slug (or this key cannot see it).
    class QueueNotFound < Error
      def initialize = super("queue_not_found", status: 404)
    end

    # 400 `idempotency_error`: a letter with this key is already in Theseus. Not a failure: the letter is there.
    class Duplicate < Error
      def initialize(status) = super("duplicate", status: status)
    end

    # Any other 4xx: Theseus refused this one letter (a missing state, an unknown country) and created nothing.
    class Refused < Error
      def initialize(status, reason) = super("refused", status: status, reason: reason)
    end

    # Theseus could not be reached, or answered 5xx or something unreadable. `ambiguous` says whether the letter may have been made.
    class Unavailable < Error
      def initialize(code, status: nil, ambiguous: false) = super(code, status: status, ambiguous: ambiguous)
    end
  end
end
