# Rack::Attack counts a throttle's requests per window: the key holds `Time.now.to_i / period`. A test that sends limit + 1 requests and expects
# the last to be refused sees the count start again when the clock crosses a window boundary in the middle of its requests (a boundary falls
# inside a half-second test about once in a hundred runs, for a one-minute throttle). Freezing the clock on the start of the current hour, which
# is a boundary of every period in use (a minute, five and ten minutes, an hour), keeps all of a test's requests in one window. It is the
# current hour and not a made-up date so that a session or a signed link made in the test's setup is still valid. The clock comes back at the
# end of the test by itself.
module ThrottleWindow
  def freeze_throttle_window = travel_to(Time.at(Time.now.to_i / 3600 * 3600).utc)
end
