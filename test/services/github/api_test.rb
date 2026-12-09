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
end
