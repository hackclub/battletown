require "digest"

# Where uploaded pictures live. Every stored image (ship screenshots, boss pictures, shop item pictures, Slack profile pictures) is, per ROW, either
# in Postgres (the bytea column, as it always was) or in a private Cloudflare R2 bucket (an opaque object key on the row). A row's own key column
# says where its bytes ARE; the Flipper flag `r2_storage` only decides where NEW bytes go (`write_mode`). So switching the flag never strands a
# picture, and a backfill is just "move rows from one state to the other".
#
# Pictures are still served THROUGH THE APP (the bucket is private: no public URL, no signed URL, nothing a browser could reach; the one exception is
# `presigned_get_url`, a one-hour link Airtable fetches once when an approved ship is sent to the YSWS submission base). By the time a
# picture gets here it is already the re-encoded WebP that ShipImages::Processor made: the original file and its name were never kept.
#
#   ImageStore.write_mode(actor)            # :postgres (flag off) or :r2 (flag on; raises NotConfigured when R2 is not set up: fail closed)
#   stored = ImageStore.put(kind: :ship, bytes: webp)   # => Stored(key, byte_size, sha256, content_type); call it OUTSIDE a database transaction
#   ImageStore.get(stored.key, expected_size: stored.byte_size)
#   ImageStore.delete(key)                  # => true (an object that is already gone counts as deleted)
#
# Deleting a ROW never deletes its object (Postgres cannot), so every removal goes through ImageStore::Deletions (an outbox written in the same
# transaction) and `r2:sweep` finds anything that slipped through. See ImageStore::Slots for the table-by-table description.
module ImageStore
  KINDS = %i[ship boss shop avatar].freeze
  # The same ceilings the database enforces for bytea rows (ship_images_byte_size_check, slack_profiles_picture_bytes_check): an R2 object cannot be
  # checked by Postgres, so put refuses what the bytea constraints would have refused.
  MAX_BYTES = { ship: 5_000_000, boss: 5_000_000, shop: 5_000_000, avatar: 100_000 }.freeze
  CONTENT_TYPE = "image/webp".freeze
  SLICE = 64 * 1024

  Stored = Data.define(:key, :byte_size, :sha256, :content_type)
  Head = Data.define(:byte_size, :sha256, :last_modified) # sha256 comes from the object's own metadata, nil when it carries none
  Entry = Data.define(:key, :byte_size, :last_modified) # one line of a bucket listing (the key is relative to R2_PREFIX)

  # The message is a fixed string built from the code: never an SDK message (those can carry a host, a bucket or a key), so an error can be
  # logged, shown to staff or put in a job run without leaking anything. `code` says what went wrong.
  class Error < StandardError
    attr_reader :code
    # The r2:check step that failed (:put, :head, ...), set by Client#check.
    attr_accessor :step

    def initialize(code = :unknown)
      @code = code.to_sym
      super("image storage: #{@code}")
    end
  end

  # R2 is not set up (or set up wrongly). Code :not_configured.
  class NotConfigured < Error
    def initialize(code = :not_configured) = super
  end

  # R2 could not do it right now: :timeout :network :server :forbidden :no_bucket :rejected :breaker_open :size_mismatch :integrity :missing_object.
  class Unavailable < Error; end

  # The bytes broke a rule (not a WebP, too big, empty, a key that is not ours): a bug in the caller, never something to show a player.
  class Refused < Error; end

  module_function

  def configured? = Config.current.configured?

  # Where a NEW picture goes for this person. Flag off: Postgres, whatever R2's state (so development, test and an unconfigured production behave as
  # they always did, with zero R2 requests). Flag on and not configured: refuse loudly instead of quietly writing to the wrong place.
  def write_mode(actor = nil)
    return :postgres unless Features.enabled?(:r2_storage, actor)
    raise NotConfigured unless configured?

    :r2
  end

  # Writes one picture (a WebP: ShipImages::Processor already made it) to a fresh random key. Call it outside any database transaction: it is a
  # network round trip. Raises Refused (a bad input), NotConfigured or Unavailable.
  def put(kind:, bytes:, profile: :interactive)
    kind = kind.to_sym
    raise Refused, :bad_kind unless KINDS.include?(kind)

    bytes = bytes.to_s.b
    check_bytes!(kind, bytes)
    raise NotConfigured unless configured?

    sha256 = Digest::SHA256.hexdigest(bytes)
    key = Keys.generate(kind)
    begin
      client(profile).put(key, bytes, content_type: CONTENT_TYPE, sha256: sha256)
    rescue Unavailable => error
      queue_unconfirmed(key, error)
      raise
    end
    Stored.new(key: key, byte_size: bytes.bytesize, sha256: sha256, content_type: CONTENT_TYPE)
  rescue Error => error
    # Never the key, the bytes or an id: the kind and the code are what an operator needs.
    Rails.logger.public_send(error.is_a?(NotConfigured) ? :error : :warn, "ImageStore: put failed kind=#{kind} code=#{error.code}")
    raise
  end

  # The bytes of an object. `expected_size` (the row's byte_size) bounds the read: a body of any other size is an error, never a picture. With a block
  # it yields the bytes in slices and returns their count (for the backfill and verify tasks).
  def get(key, expected_size: nil, profile: :interactive, &block)
    check_key!(key)
    body = client(profile).get(key, limit: expected_size || MAX_BYTES.values.max, expected_size: expected_size)
    return body unless block

    # The body is already in memory (one picture, never more than MAX_BYTES): the slices keep callers' code shaped for a stream without the SDK
    # trouble of a streamed body that a retry would write twice.
    (0...body.bytesize).step(SLICE) { |offset| yield body.byteslice(offset, SLICE) }
    body.bytesize
  end

  def head(key, profile: :interactive)
    check_key!(key)
    client(profile).head(key)
  end

  # The one exception to "no signed URL" (owner decision 2026-12-03): a short-lived GET link to a ship's screenshot, made at push time for the YSWS
  # submission base (Airtable copies the file when it creates the row). Signed locally, never stored, shown or logged. Raises NotConfigured.
  MAX_SIGNED_SECONDS = 7 * 24 * 3600 # S3's own ceiling

  def presigned_get_url(key, expires_in:, profile: :batch)
    check_key!(key)
    raise Refused, :bad_expiry unless expires_in.is_a?(Integer) && expires_in.between?(1, MAX_SIGNED_SECONDS)
    raise NotConfigured unless configured?

    client(profile).presigned_get_url(key, expires_in: expires_in)
  end

  def delete(key, profile: :batch)
    check_key!(key)
    client(profile).delete(key)
    true
  end

  # Yields every object under the prefix, page by page. `prefix` is relative to R2_PREFIX (the bucket's own listing is never exposed beyond it).
  def each_entry(prefix: nil, profile: :batch, max_pages: nil, &block)
    return enum_for(:each_entry, prefix: prefix, profile: profile, max_pages: max_pages) unless block

    client(profile).each_entry(prefix: prefix, max_pages: max_pages, &block)
  end

  # Replaces `scope.delete_all` on one of the image tables: locks the rows, writes their object keys to the outbox, deletes the rows, in ONE
  # transaction, and queues a drain for after it commits. The row count it returns is what delete_all would have. Rows without a key (Postgres rows)
  # enqueue nothing.
  def delete_rows(scope)
    slot = Slots.for_model(scope.klass)
    scope.klass.transaction do
      rows = scope.lock.pluck(:id, slot.key)
      keys = rows.filter_map(&:last)
      Deletions.enqueue(keys)
      Deletions.drain_later if keys.any? # after the outermost commit, like the Backed hooks: a removed screenshot's object should not wait for the schedule
      scope.klass.where(id: rows.map(&:first)).delete_all
    end
  end

  # The r2:check round trip: put, head, get, list, delete and head again of one tiny object under _check/. Returns { step => :ok }, and raises the
  # first failure (an Error with a code) after its best-effort cleanup.
  def check!(profile: :batch)
    raise NotConfigured unless configured?

    client(profile).check
  end

  # Drops the memoized Config, clients and breaker (tests, and a changed environment).
  def reset!
    Config.reset!
    @clients = nil
    @breaker = nil
  end

  def breaker = (@breaker ||= Breaker.new)

  # Test seam: a breaker with an injected clock.
  def breaker=(breaker)
    @breaker = breaker
    @clients = nil
  end

  # One client per profile and Config: `interactive` (web requests: one retry, behind the breaker) and `batch` (jobs and rake tasks: two retries).
  def client(profile = :interactive)
    config = Config.current
    @clients = nil unless @clients && @clients[:config].equal?(config)
    @clients ||= { config: config }
    @clients[profile] ||= Client.new(config: config, profile: profile, breaker: (breaker if profile == :interactive))
  end

  # Codes of a put whose outcome the client did not see: the request may have been stored. (A 403, a missing bucket, a rejection or an open breaker
  # is an answer, or no request at all: nothing was stored, so there is nothing to clean up.)
  UNCONFIRMED_PUT_CODES = %i[timeout network server integrity].freeze

  # A put that failed this way (a timeout, a dropped connection, an ETag that disagreed) can have left the object in the bucket while the caller
  # reports "nothing was saved": no row will ever point at it. Its key goes to the outbox (deferred a minute, so the delete cannot overtake a store
  # still landing) and the scheduled drain removes it, found or not (a delete of a missing object counts as done). Never raises: the put's own error
  # is the one that matters.
  def queue_unconfirmed(key, error)
    return unless UNCONFIRMED_PUT_CODES.include?(error.code)

    Deletions.enqueue([ key ], defer: true)
  rescue StandardError => queue_error
    Rails.logger.error("ImageStore: could not queue an unconfirmed put for deletion (#{queue_error.class}); the sweeper will find it")
  end
  private_class_method :queue_unconfirmed

  def check_bytes!(kind, bytes)
    raise Refused, :empty if bytes.empty?
    raise Refused, :too_big if bytes.bytesize > MAX_BYTES.fetch(kind)
    raise Refused, :not_webp unless bytes.byteslice(0, 4) == "RIFF".b && bytes.byteslice(8, 4) == "WEBP".b
  end
  private_class_method :check_bytes!

  def check_key!(key)
    raise Refused, :bad_key unless Keys.valid?(key)
  end
  private_class_method :check_key!
end
