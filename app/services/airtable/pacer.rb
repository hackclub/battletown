module Airtable
  # Keeps requests at least `interval` seconds apart, so one process never goes over Airtable's 5 requests a second per base (that limit is
  # shared with every other program that writes to the base, so we stay well under it). One shared instance per process; the clock and the
  # sleep are injectable for tests.
  class Pacer
    def self.shared(interval)
      @shared_mutex.synchronize do
        @shared = nil if @shared && @shared.interval != interval
        @shared ||= new(interval)
      end
    end
    @shared_mutex = Mutex.new

    attr_reader :interval

    def initialize(interval, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, sleeper: ->(seconds) { sleep(seconds) })
      @interval = interval
      @clock = clock
      @sleeper = sleeper
      @last = nil
      @mutex = Mutex.new
    end

    # Waits until the next request may go, then books it.
    def wait!
      @mutex.synchronize do
        if @last
          remaining = @last + interval - @clock.call
          @sleeper.call(remaining) if remaining.positive?
        end
        @last = @clock.call
      end
    end
  end
end
