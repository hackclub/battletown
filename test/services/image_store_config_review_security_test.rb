require "test_helper"

# Review (security): Config documents that, outside development and test, an R2_ENDPOINT override "must be a public DNS name: never this machine, the
# pod network or the cloud metadata service, so a wrong or hostile variable cannot turn the image client into a request forger". These forms all
# reach an internal address (or the pod network's own DNS suffix) and are accepted.
class ImageStoreConfigReviewSecurityTest < ActiveSupport::TestCase
  BASE = { "R2_BUCKET" => "bucket-1", "R2_ACCESS_KEY_ID" => "KEYID0123", "R2_SECRET_ACCESS_KEY" => "not-a-real-secret" }.freeze

  def production(endpoint) = ImageStore::Config.from_env(BASE.merge("R2_ENDPOINT" => endpoint), rails_env: "production")

  {
    "a Kubernetes service name (kubernetes.default.svc)" => "https://kubernetes.default.svc",
    "any in-cluster .svc name" => "https://orchard-db.prod.svc",
    "NAT64 form of the cloud metadata address" => "https://[64:ff9b::a9fe:a9fe]",
    "NAT64 form of loopback" => "https://[64:ff9b::7f00:1]",
    "6to4 form of the cloud metadata address" => "https://[2002:a9fe:a9fe::]",
    "IPv4-mapped unspecified address (::ffff:0.0.0.0, this machine)" => "https://[::ffff:0.0.0.0]",
    "IPv6 site-local range" => "https://[fec0::1]"
  }.each do |name, endpoint|
    test "production refuses an R2_ENDPOINT that is #{name}" do
      config = production(endpoint)

      assert_not config.configured?, "#{endpoint} was accepted as an endpoint (problems: #{config.problems.inspect})"
      assert_nil config.endpoint
    end
  end
end
