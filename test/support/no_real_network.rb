require "ipaddr"
require "net/http"

# A test must not talk to a real host: it would pass or fail with whatever that host answers on the day (a Hackatime that stopped rejecting a
# token turned one test red on GitHub's runners and green on a laptop). Everything the suite fakes is served from this machine (FakeHackatime,
# FakeHca) or replaces Net::HTTP.start altogether; any other connection is stopped here, loudly.
#
# It is an Exception, not a StandardError, so a client that rescues network errors and carries on cannot turn it into "service unavailable" and
# let the test pass without anyone noticing.
class RealNetworkAttempt < Exception; end # rubocop:disable Lint/InheritException

module NoRealNetwork
  # Off outside a test, and for system tests (a browser and its driver run beside the app and talk over local sockets only, and that is not
  # something these tests can show here).
  class << self
    attr_accessor :enabled
  end

  def connect
    if NoRealNetwork.enabled && !NoRealNetwork.local?(address)
      raise RealNetworkAttempt, "a test tried to open a connection to #{address}:#{port}. Point the client at a fake (FakeHackatime, FakeHca) or stub Net::HTTP.start."
    end

    super
  end

  def self.local?(host)
    host = host.to_s
    host == "localhost" || IPAddr.new(host).loopback?
  rescue IPAddr::InvalidAddressError
    false
  end
end

Net::HTTP.prepend(NoRealNetwork)
