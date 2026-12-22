require "test_helper"

class Github::ApiTest < ActiveSupport::TestCase
  Response = Struct.new(:code, :body)

  def timeouts_used(**options)
    seen = nil
    fake = ->(*_, **opts, &block) { seen = opts; block.call(Struct.new(:request).new(Response.new("200", "[]"))) }
    stub_method(Net::HTTP, :start, fake) { Github::Api.get("/x", **options) }
    seen
  end

  test "the normal call waits up to 3 seconds to connect and 5 to read" do
    seen = timeouts_used
    assert_equal [ 3, 5 ], seen.values_at(:open_timeout, :read_timeout)
  end

  test "a quick call (the dashboard's render) gives up after 1 second to connect and 1.5 to read" do
    seen = timeouts_used(quick: true)
    assert_equal [ 1, 1.5 ], seen.values_at(:open_timeout, :read_timeout)
  end

  test "a timeout is [nil, nil], never an exception" do
    stub_method(Net::HTTP, :start, ->(*, **) { raise Net::ReadTimeout }) do
      assert_equal [ nil, nil ], Github::Api.get("/x", quick: true)
    end
  end

  # A repository that was renamed answers 301 with its new address (ship 50 on 2026-12-21: every repository check on it read "unchecked").
  RedirectResponse = Struct.new(:code, :body, :headers) do
    def [](name) = headers[name.to_s.downcase]
  end

  def redirected(first_location, redirects_to: [])
    paths = []
    answers = [ RedirectResponse.new("301", "{}", { "location" => first_location }), *redirects_to, RedirectResponse.new("200", "{\"ok\":true}", {}) ]
    connection = Object.new
    connection.define_singleton_method(:request) { |_request| answers.shift }
    fake = ->(*, **, &block) { block.call(connection) }
    result = nil
    stub_method(Net::HTTP, :start, fake) { result = Github::Api.get("/repos/old/name") }
    [ result, answers ]
  end

  test "a moved repository's 301 is followed to its new address on api.github.com" do
    result, = redirected("https://api.github.com/repositories/42")
    assert_equal [ 200, "{\"ok\":true}" ], result
  end

  test "a redirect to any other host is not followed" do
    result, = redirected("https://evil.example/steal")
    assert_equal 301, result.first
  end
end
