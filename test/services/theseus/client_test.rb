require "test_helper"
require_relative "../../support/theseus_stub_helper"

# The Theseus client against a loopback stand-in (real Net::HTTP, real sockets): what it sends, what each answer becomes, and that the key
# never leaves the Authorization header. Never the real Theseus.
class Theseus::ClientTest < ActiveSupport::TestCase
  include TheseusStubHelper

  ADDRESS = { first_name: "Pat", last_name: "Example", line_1: "1 Example Street", city: "Exampleville", state: "EX", postal_code: "00000", country: "US" }.freeze

  def client(**options) = Theseus::Client.new(open_timeout: 1, read_timeout: 1, **options)

  def create(**options) = client.create_letter(queue: "battletown-free-stickers", address: ADDRESS, idempotency_key: "key-1", **options)

  test "one POST to the queue, with the key as a bearer header, the address, the idempotency key and the optional email and metadata, returns the letter id" do
    id = create(recipient_email: "pat@example.com", metadata: { battletown_order_id: 7 })

    assert_equal "ltr!fake0001", id
    request = @theseus.posts.sole
    assert_equal "/api/v1/letter_queues/battletown-free-stickers", request.path
    assert_equal "Bearer #{FakeTheseus::KEY}", request.headers["authorization"]
    assert_equal "application/json", request.headers["content-type"]
    assert_equal "key-1", request.json["idempotency_key"]
    assert_equal "pat@example.com", request.json["recipient_email"]
    assert_equal({ "battletown_order_id" => 7 }, request.json["metadata"])
    assert_equal "Exampleville", request.json.dig("address", "city")
    refute_includes request.body, FakeTheseus::KEY
  end

  test "an email or metadata that is not given is not sent" do
    create

    assert_equal %w[address idempotency_key], @theseus.posts.sole.json.keys.sort
  end

  test "no key is a NotConfigured error and nothing is sent" do
    error = assert_raises(Theseus::Error::NotConfigured) { client(api_key: nil).create_letter(queue: "battletown-free-stickers", address: ADDRESS, idempotency_key: "k") }

    assert_equal "not_configured", error.code
    assert_empty @theseus.requests
  end

  test "a key with a trailing newline still works" do
    ENV["THESEUS_API_KEY"] = "#{FakeTheseus::KEY}\n"

    assert_equal "ltr!fake0001", Theseus::Client.new.create_letter(queue: "battletown-free-stickers", address: ADDRESS, idempotency_key: "k")
  end

  test "the same idempotency key twice is a Duplicate, not a failure to hide: nothing says what the first letter's id was" do
    create
    error = assert_raises(Theseus::Error::Duplicate) { create }

    assert_equal [ "duplicate", 400 ], [ error.code, error.status ]
    assert_equal 1, @theseus.letters.size
  end

  test "a wrong key is Unauthorized, a queue that does not exist is QueueNotFound" do
    assert_raises(Theseus::Error::Unauthorized) { Theseus::Client.new(api_key: "wrong").create_letter(queue: "battletown-free-stickers", address: ADDRESS, idempotency_key: "k") }
    assert_raises(Theseus::Error::QueueNotFound) { client.create_letter(queue: "no-such-queue", address: ADDRESS, idempotency_key: "k") }
  end

  test "a refused address is Refused with Theseus's field names as the reason, and no address text anywhere in the message" do
    error = assert_raises(Theseus::Error::Refused) { client.create_letter(queue: "battletown-free-stickers", address: ADDRESS.except(:state), idempotency_key: "k") }

    assert_equal [ "refused", 422 ], [ error.code, error.status ]
    assert_equal "State can't be blank", error.reason
    refute_includes error.message, "Exampleville"
    refute error.ambiguous?
  end

  test "a 500 is Unavailable and ambiguous, a refused connection is Unavailable and not" do
    @theseus.on_post { |_request, _fake| [ 500, { "error" => "boom" } ] }
    error = assert_raises(Theseus::Error::Unavailable) { create }
    assert_equal [ "server_error", true ], [ error.code, error.ambiguous? ]

    @theseus.stop
    error = assert_raises(Theseus::Error::Unavailable) { create }
    assert_equal [ "connection_failed", false ], [ error.code, error.ambiguous? ]
  end

  test "no answer in time is a timeout, ambiguous (the letter may exist)" do
    @theseus.on_post { |_request, _fake| :hang }
    error = assert_raises(Theseus::Error::Unavailable) { create }

    assert_equal [ "timeout", true ], [ error.code, error.ambiguous? ]
  end

  test "a connection dropped after the request was sent is ambiguous" do
    @theseus.on_post { |_request, _fake| :drop }
    error = assert_raises(Theseus::Error::Unavailable) { create }

    assert_equal true, error.ambiguous?
  end

  test "a success without a readable letter id is the doubtful case, not a success" do
    @theseus.on_post { |_request, _fake| [ 201, { "status" => "queued" } ] }
    error = assert_raises(Theseus::Error::Unavailable) { create }

    assert_equal [ "unreadable_answer", true ], [ error.code, error.ambiguous? ]
  end

  test "plain http to a real host, a queue name that is not a slug and an empty idempotency key are refused before anything is sent" do
    assert_raises(Theseus::Error::Misconfigured) { Theseus::Client.new(url: "http://mail.example.com") }
    assert_raises(Theseus::Error::Misconfigured) { client.create_letter(queue: "../admin", address: ADDRESS, idempotency_key: "k") }
    assert_raises(Theseus::Error::Misconfigured) { client.create_letter(queue: "Free Stickers", address: ADDRESS, idempotency_key: "k") }
    assert_raises(ArgumentError) { client.create_letter(queue: "battletown-free-stickers", address: ADDRESS, idempotency_key: "") }
    assert_empty @theseus.requests
  end

  test "problem names what is wrong with the settings, in words for staff, or is nil when the button can work" do
    assert_nil Theseus::Client.problem
    assert_predicate Theseus::Client, :configured?

    ENV["THESEUS_QUEUE"] = "Free Stickers"
    assert_match(/THESEUS_QUEUE/, Theseus::Client.problem)
    ENV.delete("THESEUS_QUEUE")
    ENV["THESEUS_URL"] = "http://mail.example.com"
    assert_match(/THESEUS_URL/, Theseus::Client.problem)
    ENV["THESEUS_URL"] = "not a url"
    assert_match(/THESEUS_URL/, Theseus::Client.problem)
    ENV["THESEUS_URL"] = @theseus.url
    ENV.delete("THESEUS_API_KEY")
    assert_match(/THESEUS_API_KEY/, Theseus::Client.problem)
    refute_predicate Theseus::Client, :configured?
  end

  test "the key never shows in inspect" do
    refute_includes client.inspect, FakeTheseus::KEY
  end
end
