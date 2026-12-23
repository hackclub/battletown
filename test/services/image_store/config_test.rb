require "test_helper"

class ImageStoreConfigTest < ActiveSupport::TestCase
  ACCOUNT = "0123456789abcdef0123456789abcdef".freeze
  FULL = { "R2_ACCOUNT_ID" => ACCOUNT, "R2_BUCKET" => "battletown-images", "R2_ACCESS_KEY_ID" => "AKIDEXAMPLE0123", "R2_SECRET_ACCESS_KEY" => "s3cr3t/ExampleValue+1" }.freeze

  def config(env = {}, rails_env = "production") = ImageStore::Config.from_env(FULL.merge(env).compact, rails_env: rails_env)

  test "configured with the four variables, on the account's Cloudflare endpoint" do
    result = config
    assert result.configured?
    assert_empty result.problems
    assert_equal "https://#{ACCOUNT}.r2.cloudflarestorage.com", result.endpoint
    assert_equal :cloudflare, result.endpoint_kind
    assert_equal "", result.prefix
    assert_equal 5, result.connect_timeout
    assert_equal 15, result.read_timeout
  end

  test "each missing or malformed setting is reported by NAME only" do
    assert_equal [ "R2_BUCKET" ], config("R2_BUCKET" => nil).problems
    assert_equal [ "R2_BUCKET" ], config("R2_BUCKET" => "Not A Bucket").problems
    assert_equal [ "R2_ACCESS_KEY_ID" ], config("R2_ACCESS_KEY_ID" => nil).problems
    assert_equal [ "R2_SECRET_ACCESS_KEY" ], config("R2_SECRET_ACCESS_KEY" => "has a space").problems
    assert_equal [ "R2_ACCOUNT_ID" ], config("R2_ACCOUNT_ID" => nil).problems
    assert_equal [ "R2_ACCOUNT_ID" ], config("R2_ACCOUNT_ID" => "not-hex").problems
    assert_equal [ "R2_PREFIX" ], config("R2_PREFIX" => "Bad/Prefix").problems
    assert_equal %w[R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_ACCOUNT_ID], ImageStore::Config.from_env({}, rails_env: "production").problems
    assert_not config("R2_BUCKET" => nil).configured?
  end

  test "a value pasted with a newline or spaces is cleaned, not refused" do
    assert config("R2_BUCKET" => " battletown-images\n", "R2_SECRET_ACCESS_KEY" => "s3cr3t\n").configured?
  end

  test "R2_ENDPOINT overrides the account endpoint (an https URL; the account id is then not needed)" do
    result = config("R2_ENDPOINT" => "https://#{ACCOUNT}.eu.r2.cloudflarestorage.com/", "R2_ACCOUNT_ID" => nil)
    assert result.configured?
    assert_equal "https://#{ACCOUNT}.eu.r2.cloudflarestorage.com", result.endpoint
    assert_equal :custom, result.endpoint_kind
  end

  test "plain http only for a loopback host in development and test" do
    assert_equal [ "R2_ENDPOINT:insecure" ], config("R2_ENDPOINT" => "http://r2.example.com").problems
    assert_equal [ "R2_ENDPOINT:insecure" ], config({ "R2_ENDPOINT" => "http://127.0.0.1:9000" }, "production").problems
    assert_equal [ "R2_ENDPOINT:insecure" ], config({ "R2_ENDPOINT" => "http://localhost:9000" }, "staging").problems

    development = config({ "R2_ENDPOINT" => "http://127.0.0.1:9000" }, "development")
    assert development.configured?
    assert_equal :local, development.endpoint_kind
    assert_equal "http://127.0.0.1:9000", development.endpoint
    assert_equal [ "R2_ENDPOINT:insecure" ], config({ "R2_ENDPOINT" => "http://r2.example.com" }, "development").problems
    assert config({ "R2_ENDPOINT" => "http://[::1]:9000" }, "development").configured?
    assert config({ "R2_ENDPOINT" => "http://localhost:9000" }, "test").configured?
  end

  test "the endpoint must be a plain origin: no userinfo, path, query, fragment or other scheme" do
    [ "https://user:pass@r2.example.com", "https://r2.example.com/bucket", "https://r2.example.com/?x=1", "https://r2.example.com/#f", "ftp://r2.example.com",
      "not a url", "https://" ].each do |url|
      assert_equal [ "R2_ENDPOINT:invalid" ], config("R2_ENDPOINT" => url).problems, url
    end
  end

  test "in the test environment only an explicit loopback endpoint counts, so a real credential in .env can never reach a test" do
    assert_equal [ "R2_ENDPOINT" ], config({}, "test").problems, "the account id is ignored: no endpoint is derived in a test"
    assert_equal [ "R2_ENDPOINT:not_loopback_in_test" ], config({ "R2_ENDPOINT" => "https://#{ACCOUNT}.r2.cloudflarestorage.com" }, "test").problems
    assert config({ "R2_ENDPOINT" => "http://127.0.0.1:1234" }, "test").configured?
    assert_nil config({}, "test").endpoint
  end

  test "the prefix is normalised to name/ and never contains a path" do
    assert_equal "staging/", config("R2_PREFIX" => "staging").prefix
    assert_equal "a_b-1/", config("R2_PREFIX" => "a_b-1").prefix
    assert_equal "", config("R2_PREFIX" => nil).prefix
    assert_not config("R2_PREFIX" => "../x").configured?
  end

  test "inspect, to_s and problems never contain a setting" do
    result = config("R2_PREFIX" => "staging")
    text = [ result.inspect, result.to_s, "#{result}", result.problems.join, config("R2_BUCKET" => nil).inspect, result.pretty_inspect, result.to_json, result.as_json.to_s ].join(" ")

    [ ACCOUNT, "battletown-images", "AKIDEXAMPLE0123", "s3cr3t", "staging", "cloudflarestorage" ].each { |secret| assert_not_includes text, secret }
    assert_equal "#<ImageStore::Config configured=yes>", result.inspect
    assert_equal "#<ImageStore::Config configured=no>", config("R2_BUCKET" => nil).inspect
  end

  test "current follows the environment, and overrides lay over it until reset" do
    ImageStore::Config.reset!
    assert_not ImageStore::Config.current.configured?, "the test helper scrubbed every R2_* variable"

    ENV["R2_BUCKET"] = "some-bucket"
    ENV["R2_ACCESS_KEY_ID"] = "id"
    ENV["R2_SECRET_ACCESS_KEY"] = "secret"
    ENV["R2_ENDPOINT"] = "http://127.0.0.1:9999"
    assert ImageStore::Config.current.configured?
    assert_same ImageStore::Config.current, ImageStore::Config.current, "memoized"

    ImageStore::Config.override(read_timeout: 0.3)
    assert_equal 0.3, ImageStore::Config.current.read_timeout
    assert_equal "some-bucket", ImageStore::Config.current.bucket
    ENV["R2_BUCKET"] = "other-bucket"
    assert_equal "other-bucket", ImageStore::Config.current.bucket
    assert_equal 0.3, ImageStore::Config.current.read_timeout

    ImageStore::Config.reset!
    assert_equal 15, ImageStore::Config.current.read_timeout
  ensure
    ImageStore::Config.reset!
  end

  test "the test helper removed every R2 variable from the environment" do
    assert_empty(ImageStore::Config::ENV_NAMES.select { |name| ENV.key?(name) })
  end
end
