# Deleting a person (Privacy::Deleter) or disconnecting Hackatime revokes their stored tokens at Hackatime and at Hack Club Auth, best effort. A
# test that is about something else but deletes a person who holds tokens would send those calls to the real hosts: slow, and passing or failing
# with whatever they answer on the day. Including this module replaces both revokers for the test and records what they were asked to revoke
# (`revoked_tokens`, as [:hackatime or :hca, token]); the tests of the revocation itself use FakeHackatime and FakeHca instead.
module TokenRevocationDouble
  attr_reader :revoked_tokens

  def self.included(base)
    base.setup { stub_token_revocation }
    base.teardown { restore_token_revocation }
  end

  def stub_token_revocation
    @revoked_tokens = []
    revoked = @revoked_tokens
    @original_hackatime_revoke = Hackatime::Client.method(:revoke)
    @original_hca_revoke = Hca::TokenRevoker.method(:call)
    Hackatime::Client.define_singleton_method(:revoke) { |token, **| revoked << [ :hackatime, token ]; nil }
    Hca::TokenRevoker.define_singleton_method(:call) { |*tokens, **| revoked.concat(tokens.flatten.map { |token| [ :hca, token ] }); 0 }
  end

  def restore_token_revocation
    Hackatime::Client.define_singleton_method(:revoke, @original_hackatime_revoke) if @original_hackatime_revoke
    Hca::TokenRevoker.define_singleton_method(:call, @original_hca_revoke) if @original_hca_revoke
  end
end
