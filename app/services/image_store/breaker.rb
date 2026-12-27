module ImageStore
  # A circuit breaker for web requests, one per process, in memory. A cloud outage must not pin every Puma thread (3 per process) for the 5 s connect
  # plus 15 s read on each image request of a page full of pictures: after THRESHOLD failures within WINDOW seconds it answers instantly with
  # Unavailable(:breaker_open) for COOLDOWN seconds, then lets one probe request through (half open) and closes again when that succeeds.
  #
  # Only failures that mean "R2 is not working" count. A missing object or a body of the wrong size is a problem with one picture, not an outage.
  class Breaker
    COUNTED = %i[timeout network server forbidden no_bucket rejected].freeze
    THRESHOLD = 5
    WINDOW = 30
    COOLDOWN = 20

    def initialize(threshold: THRESHOLD, window: WINDOW, cooldown: COOLDOWN, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @threshold = threshold
      @window = window
      @cooldown = cooldown
      @clock = clock
      @mutex = Mutex.new
      @failures = []
      @open_until = nil
      @probing = false
    end

    # Runs the block unless the breaker is open; counts an Unavailable it raises.
    def call
      admit!
      settled = false
      begin
        result = yield
      rescue Unavailable => error
        settled = true
        COUNTED.include?(error.code) ? failed(error) : succeeded # R2 answered, so it is up: only that one picture is the problem
        raise
      end
      settled = true
      succeeded
      result
    ensure
      # Any other exception (a bug, NotConfigured) says nothing about R2, but a probe that dies must not keep the breaker half open for good.
      # (`settled` is nil when admit! itself refused: that request never held the probe, so it must not release it.)
      release_probe if settled == false
    end

    def open? = @mutex.synchronize { !@open_until.nil? && @clock.call < @open_until }

    # "open", "half_open" or "closed", for the admin page.
    def state
      @mutex.synchronize do
        if @open_until.nil? then "closed"
        elsif @clock.call < @open_until then "open"
        else "half_open"
        end
      end
    end

    def reset!
      @mutex.synchronize do
        @failures.clear
        @open_until = nil
        @probing = false
      end
    end

    private

    def admit!
      @mutex.synchronize do
        return if @open_until.nil?
        raise Unavailable, :breaker_open if @clock.call < @open_until || @probing

        @probing = true # the cool-down is over: this request is the one probe
      end
    end

    def release_probe = @mutex.synchronize { @probing = false }

    def failed(error)
      @mutex.synchronize do
        now = @clock.call
        was_probe = @probing
        @probing = false
        @failures.reject! { |at| at < now - @window }
        @failures << now
        return unless was_probe || @failures.size >= @threshold

        Rails.logger.error("ImageStore: breaker open code=#{error.code}") if @open_until.nil?
        @open_until = now + @cooldown
      end
    end

    def succeeded
      @mutex.synchronize do
        @probing = false
        @failures.clear
        unless @open_until.nil?
          @open_until = nil
          Rails.logger.info("ImageStore: breaker closed")
        end
      end
    end
  end
end
