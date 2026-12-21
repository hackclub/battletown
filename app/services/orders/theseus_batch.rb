module Orders
  # "Send all letter mail to Theseus": every waiting letter-mail order (Order.letter_mail_ready: requested, with an address; today the free signup
  # sticker) goes to Theseus's batch queue as one letter each and is marked fulfilled (Orders::SendToTheseus). Run by an admin from the staff order
  # queue, in the request: it works through the orders oldest first and stops at a time limit, so a long queue takes a few clicks and each click
  # says how many are left. Repeating it is harmless (each order's letter has an idempotency key, and a sent order is no longer waiting).
  #
  #   summary = Orders::TheseusBatch.call(by: admin)
  #   summary.sent, summary.already_there, summary.failures, summary.stopped_because ...
  #
  # An order Theseus refuses (an address it cannot read) is listed with Theseus's reason and left requested, so staff can fix the address, put it on
  # hold or cancel it; it is tried again on the next click. A problem that would hit every order (no API key, a refused key, no such queue,
  # Theseus down) stops the run at once instead of failing the whole list one by one. One audit row, `orders_sent_to_theseus`, records the totals;
  # each fulfilled order also has its own `order_fulfilled` row (with `via: theseus`) and history line.
  class TheseusBatch
    DEADLINE_SECONDS = 20
    # Failures kept for the staff message (a flash lives in a cookie, so it stays short).
    FAILURES_SHOWN = 8
    # The flash key that carries the failure lines to the queue page, which shows them in the Theseus panel until the next page load instead of as a
    # nine-second toast (the layout leaves it out of the toasts, like its other page-data flashes).
    FLASH = "theseus_failures".freeze
    # Codes that mean the address itself has to change (or the order be held or cancelled); any other failure is Theseus or the network, and pressing again is right.
    ADDRESS_CODES = %w[refused address_incomplete].freeze

    Failure = Data.define(:order_id, :error_code, :reason)

    # `left`: letter mail still waiting to be tried (ready and not refused in this run). Refused orders are in `failures`, not in `left`.
    Summary = Data.define(:sent, :already_there, :skipped, :failures, :stopped_because, :left) do
      def failed = failures.size

      def done = sent + already_there

      def stopped? = stopped_because.present?
    end

    def self.call(...) = new(...).call

    def initialize(by:, client: Theseus::Client.new, queue: Theseus::Client.queue, deadline_seconds: DEADLINE_SECONDS)
      @by = by
      @client = client
      @queue = queue
      @deadline_seconds = deadline_seconds
    end

    # How many orders the button would send now, and how many letter-mail orders still need an address (shown beside the button).
    def self.counts
      { ready: Order.letter_mail_ready.count, without_address: Order.letter_mail.where(status: "requested").count - Order.letter_mail_ready.count }
    end

    def call
      @sent = @already = @skipped = 0
      @failures = []
      @stopped = nil
      started = monotonic
      begin
        Order.letter_mail_ready.order(:id).pluck(:id).each do |id|
          if monotonic - started >= @deadline_seconds
            @stopped = "time_limit"
            break
          end
          break if process(id)
        end
      rescue StandardError => error
        # A failure outside any one order (the database): stop here, keep what was sent, and still write the audit row for it.
        Rails.logger.error("Orders::TheseusBatch: stopped by #{error.class}")
        @stopped = "unexpected"
      end
      summary = build_summary
      record_audit(summary)
      summary
    end

    private

    # Returns true when the run should stop (a problem that every following order would meet too).
    def process(id)
      order = Order.find_by(id: id)
      return false unless order

      outcome = SendToTheseus.call(order: order, by: @by, client: @client, queue: @queue)
      tally(outcome)
      return false unless outcome.systemic?

      @stopped = outcome.error_code
      true
    end

    def tally(outcome)
      case outcome.status
      when :sent then @sent += 1
      when :already_there then @already += 1
      when :skipped then @skipped += 1
      else
        # A problem that stops the run is reported as the reason it stopped, not once more as a failed order.
        @failures << Failure.new(order_id: outcome.order_id, error_code: outcome.error_code, reason: outcome.reason) unless outcome.systemic?
      end
    end

    def build_summary
      Summary.new(sent: @sent, already_there: @already, skipped: @skipped, failures: @failures, stopped_because: @stopped,
                  left: [ Order.letter_mail_ready.count - @failures.size, 0 ].max)
    end

    def record_audit(summary)
      AdminAudit.record!(actor: @by, action: "orders_sent_to_theseus", subject: [ "orders", 0 ],
                         metadata: { sent: summary.sent, already_there: summary.already_there, skipped: summary.skipped, failed: summary.failed,
                                     left: summary.left, stopped: summary.stopped_because })
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
