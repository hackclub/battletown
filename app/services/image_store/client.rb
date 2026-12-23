require "digest"

module ImageStore
  # The only file that knows about the AWS SDK. It talks the S3 protocol to R2 (put, get, head, delete, list: nothing else, so no delete_objects,
  # which needs a checksum header, and no copy_object) and turns every SDK or network error into an ImageStore::Error with a CODE and a fixed
  # message: an SDK message can carry a host, a bucket or a key, so it is never copied, and the original error is not kept as a cause either.
  #
  # `profile: :interactive` is for web requests (one retry, and the breaker answers instantly while R2 is down); `profile: :batch` is for jobs and
  # rake tasks (two retries, no breaker).
  #
  # The SDK is required on first use, so a process that never touches R2 does not load it.
  class Client
    ATTEMPTS = { interactive: 2, batch: 3 }.freeze
    LIST_PAGE = 1000
    # Metadata names R2 returns lowercase; ours is the picture's own SHA-256, which lets a HEAD prove the object is the one we meant.
    SHA_METADATA = "sha256".freeze

    # Raised by BoundedBuffer when a body is larger than the row said it would be.
    class Overflow < StandardError; end

    # Where a GET's body goes: a String that refuses to grow past `limit`, so one bad object can never take more memory than the row's byte_size.
    # The SDK also asks for truncate (when it retries), rewind and size.
    class BoundedBuffer
      def initialize(limit)
        @limit = limit
        @bytes = String.new(encoding: Encoding::BINARY)
      end

      def write(chunk)
        raise Overflow if @bytes.bytesize + chunk.bytesize > @limit

        @bytes << chunk
        chunk.bytesize
      end

      def truncate(_length = 0) = @bytes.clear
      def rewind = 0
      def size = @bytes.bytesize
      def read(*) = nil
      attr_reader :bytes
    end

    def initialize(config:, profile:, breaker: nil)
      raise ArgumentError, "unknown profile #{profile.inspect}" unless ATTEMPTS.key?(profile)

      @config = config
      @profile = profile
      @breaker = breaker
    end

    def put(key, bytes, content_type:, sha256:)
      guard do
        response = sdk.put_object(bucket: bucket, key: object_key(key), body: bytes, content_type: content_type, metadata: { SHA_METADATA => sha256 })
        etag = response.etag.to_s.delete('"')
        # R2 answers a single-part put with the hex MD5 of what it stored: a different one means the bytes changed on the way.
        raise Unavailable, :integrity if etag.match?(/\A\h{32}\z/) && etag != Digest::MD5.hexdigest(bytes)
      end
    end

    # The object's bytes, never more than `limit`, and exactly `expected_size` when that is given.
    def get(key, limit:, expected_size: nil)
      guard do
        buffer = BoundedBuffer.new(limit)
        sdk.get_object(bucket: bucket, key: object_key(key), response_target: buffer)
        raise Unavailable, :size_mismatch if expected_size && buffer.size != expected_size

        buffer.bytes
      end
    end

    # A GET link to the object that works for `expires_in` seconds, signed here (no request is made). Only for the push of approved ships to the
    # YSWS submission base, whose Screenshot field Airtable fills by fetching the link once (UnifiedYsws::Push); never stored, shown or logged.
    def presigned_get_url(key, expires_in:)
      guard do
        client = sdk
        Aws::S3::Presigner.new(client: client).presigned_url(:get_object, bucket: bucket, key: object_key(key), expires_in: expires_in)
      end
    end

    # Head of the object, or nil when it does not exist.
    def head(key)
      guard do
        response = sdk.head_object(bucket: bucket, key: object_key(key))
        Head.new(byte_size: response.content_length, sha256: response.metadata&.dig(SHA_METADATA), last_modified: response.last_modified)
      rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
        nil
      end
    end

    # An object that is not there counts as deleted (S3 answers 204 either way).
    def delete(key)
      guard do
        sdk.delete_object(bucket: bucket, key: object_key(key))
        true
      rescue Aws::S3::Errors::NoSuchKey, Aws::S3::Errors::NotFound
        true
      end
    end

    # Yields every object under `prefix` (relative to R2_PREFIX; its listing never leaves it), page by page.
    def each_entry(prefix: nil, max_pages: nil)
      token = nil
      pages = 0
      loop do
        page = guard do
          sdk.list_objects_v2(bucket: bucket, prefix: "#{@config.prefix}#{prefix}", continuation_token: token, max_keys: LIST_PAGE)
        end
        page.contents.each do |object|
          yield Entry.new(key: object.key.delete_prefix(@config.prefix), byte_size: object.size, last_modified: object.last_modified)
        end
        pages += 1
        token = page.next_continuation_token
        break unless page.is_truncated && token.present? && (max_pages.nil? || pages < max_pages)
      end
    end

    # The r2:check round trip. Always tries to delete what it wrote. Returns { put: :ok, ... }; raises the first Error, with `step` set.
    def check
      key = "_check/#{SecureRandom.uuid}.txt"
      body = "battletown r2:check".b
      sha256 = Digest::SHA256.hexdigest(body)
      results = {}
      step = :put
      begin
        put(key, body, content_type: "text/plain", sha256: sha256)
        results[:put] = :ok
        step = :head
        head = head(key)
        raise Unavailable, :missing_object unless head && head.byte_size == body.bytesize && head.sha256 == sha256
        results[:head] = :ok
        step = :get
        raise Unavailable, :size_mismatch unless get(key, limit: body.bytesize, expected_size: body.bytesize) == body
        results[:get] = :ok
        step = :list
        listed = false
        each_entry(prefix: "_check/", max_pages: 1) { |entry| listed ||= entry.key == key }
        raise Unavailable, :missing_object unless listed
        results[:list] = :ok
        step = :delete
        delete(key)
        results[:delete] = :ok
        step = :gone
        raise Unavailable, :size_mismatch if head(key)
        results[:gone] = :ok
      rescue Error => error
        error.step = step
        raise
      ensure
        begin
          delete(key) unless results[:delete]
        rescue Error
          nil # the error being raised is the one that matters; a leftover under _check/ is harmless
        end
      end
      results
    end

    private

    def bucket = @config.bucket

    def object_key(key) = "#{@config.prefix}#{key}"

    # Breaker (web profile only) around the translation of every error.
    def guard(&block)
      @breaker ? @breaker.call { translate(&block) } : translate(&block)
    end

    def translate
      yield
    rescue Error
      raise
    rescue Overflow
      fail_with(Unavailable, :size_mismatch)
    rescue Aws::S3::Errors::ServiceError => error
      fail_with(Unavailable, classify(error))
    rescue Seahorse::Client::NetworkingError => error
      fail_with(Unavailable, error.original_error.is_a?(Timeout::Error) ? :timeout : :network)
    rescue Aws::Errors::MissingCredentialsError, Aws::Errors::MissingRegionError, Aws::Errors::NoSuchEndpointError
      fail_with(NotConfigured, :not_configured)
    rescue Timeout::Error
      fail_with(Unavailable, :timeout)
    rescue SystemCallError, IOError, SocketError, OpenSSL::SSL::SSLError
      fail_with(Unavailable, :network)
    rescue StandardError
      fail_with(Unavailable, :network)
    end

    # Raised with no cause: the original error's message is not ours to keep.
    def fail_with(klass, code) = raise(klass.new(code), cause: nil)

    # What the object store said, as a code. 404 is "no such bucket" or "no such object"; a missing bucket is a configuration problem.
    def classify(error)
      status = error.context&.http_response&.status_code.to_i
      code = error.code.to_s
      if code == "NoSuchBucket" then :no_bucket
      elsif %w[NoSuchKey NotFound].include?(code) || status == 404 then :missing_object
      elsif [ 401, 403 ].include?(status) || %w[AccessDenied InvalidAccessKeyId SignatureDoesNotMatch Forbidden].include?(code) then :forbidden
      elsif status >= 500 || status == 429 || %w[SlowDown ServiceUnavailable InternalError].include?(code) then :server
      else :rejected
      end
    end

    def sdk
      # The one choke point for every request: a half-set environment (credentials but no usable endpoint, say) must never reach the SDK, whose
      # default endpoint is Amazon's, not ours. `put` checks this too, but a keyed row is READ with the flag off and `get` has no other gate.
      raise NotConfigured unless @config.configured?

      @sdk ||= begin
        require "aws-sdk-s3"
        # Explicit everything, so the SDK never walks its default chain (AWS_* environment variables, shared files, the instance metadata endpoint)
        # and never logs a request. (Net::HTTP still honours a lowercase http_proxy/https_proxy variable: a proxy only ever sees a TLS tunnel.) `when_required` for both checksum settings: R2 rejects the newer
        # default (CRC trailers) on some operations. Path style because a custom endpoint has no bucket sub-domain; region "auto" is what R2 expects.
        Aws::S3::Client.new(
          region: "auto", endpoint: @config.endpoint, force_path_style: true,
          credentials: Aws::Credentials.new(@config.access_key_id, @config.secret_access_key),
          request_checksum_calculation: "when_required", response_checksum_validation: "when_required",
          http_open_timeout: @config.connect_timeout, http_read_timeout: @config.read_timeout,
          retry_mode: "standard", max_attempts: ATTEMPTS.fetch(@profile),
          logger: nil, http_proxy: nil, endpoint_discovery: false
        )
      end
    end
  end
end
