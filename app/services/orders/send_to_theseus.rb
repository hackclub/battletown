module Orders
  # Sends ONE letter-mail order (Order::LETTER_MAIL_KINDS: today the free signup sticker) to Theseus, Hack Club's mail service, and marks it
  # fulfilled. Staff do this for every waiting order at once through Orders::TheseusBatch; this is the one-order step it repeats.
  #
  #   outcome = Orders::SendToTheseus.call(order: order, by: admin)
  #   outcome.status  # :sent, :already_there, :skipped or :failed
  #
  # Under the buyer's row lock and the order's (CONTRACT, "Row lock order"), so a buyer cancelling at the same moment waits and then finds the order
  # sent, or is first and the order is skipped here: a cancelled order never gets a letter. Inside the lock it checks the order is still requested,
  # still letter mail and still has an address, posts the letter, and only then marks the order fulfilled (Orders::Fulfil, with the letter's id in
  # its history note), so a refused or unreachable Theseus leaves the order exactly as it was and the next click tries it again.
  #
  # Safe to repeat. The letter's idempotency key is the order's id, so when Theseus answered the first try but the fulfil did not commit, the next
  # try gets Duplicate back: the letter is there, and the order is marked fulfilled with a note saying so (the letter's id is not given back).
  #
  # The address is read here (the one place besides the buyer's own pages and the audited staff reveal) and goes only into the request to
  # Theseus: never into a log, the order's history, the audit trail or an error. Nothing about it is returned either.
  class SendToTheseus
    # Failures that every following order would meet too (no key, a refused key, no such queue, a bad setting, Theseus down, slow or answering
    # nonsense): the batch stops at the first one.
    SYSTEMIC_CODES = %w[not_configured misconfigured unauthorized queue_not_found connection_failed connection_lost server_error timeout unreadable_answer
                        unexpected_status].freeze

    # `status` is :sent (a new letter, `letter_id` is its id), :already_there (Theseus already held this order's letter), :skipped (`reason` says
    # why: not waiting any more, no address) or :failed (`error_code` and `reason`: nothing changed, except for `not_marked`, where the letter is queued).
    Outcome = Data.define(:order_id, :status, :letter_id, :error_code, :reason) do
      def sent? = status == :sent
      def already_there? = status == :already_there
      def skipped? = status == :skipped
      def failed? = status == :failed
      # The batch should stop here, because the next order would fail the same way.
      def systemic? = failed? && SYSTEMIC_CODES.include?(error_code)
    end

    # The fulfil that records the move came from Theseus: same rules as any staff fulfil, plus `via` in the audit row.
    class TheseusFulfil < Orders::Fulfil
      private

      def audit_extra = { via: "theseus" }
    end

    def self.call(...) = new(...).call

    def initialize(order:, by:, client: Theseus::Client.new, queue: Theseus::Client.queue)
      @order = order
      @by = by
      @client = client
      @queue = queue
    end

    def call
      outcome = nil
      User.find(@order.user_id).with_lock do
        @order.lock!
        outcome = skip_reason ? skipped(skip_reason) : send_letter
      end
      outcome
    rescue StandardError => error
      # Anything we did not plan for (a database error, an address that will not decrypt): this order fails, the transaction is rolled back, and the
      # batch goes on with the next. Only the class is kept, never the message, which could quote the address.
      Rails.logger.error("Orders::SendToTheseus: order #{@order.id} failed with #{error.class}")
      failed("unexpected", error.class.name)
    end

    private

    def skip_reason
      return "No longer waiting." unless @order.requested? && @order.letter_mail?

      "No shipping address." unless address
    end

    def address = @address ||= OrderAddress.find_by(order_id: @order.id)

    def send_letter
      missing = missing_fields
      return failed("address_incomplete", "Theseus needs a state and a postal code on the address (missing: #{missing.join(' and ')})") if missing.any?

      settle("Sent to Theseus (letter %s).", :sent, post_letter)
    rescue Theseus::Error::Duplicate
      settle("Already in Theseus: a letter for this order was queued earlier.", :already_there)
    rescue Theseus::Error => error
      failed(error.code, error.reason)
    end

    # The order is marked fulfilled only once the letter is in Theseus. If it cannot be (it changed under us), the letter is queued but the order is
    # not marked: the next try finds the letter (Duplicate) and settles it.
    def settle(note, status, letter_id = nil)
      TheseusFulfil.call(order: @order, by: @by, as: :staff, note: letter_id ? format(note, letter_id) : note)
      Outcome.new(order_id: @order.id, status: status, letter_id: letter_id, error_code: nil, reason: nil)
    rescue Shop::Error => error
      failed("not_marked", "Queued in Theseus but not marked fulfilled: #{error.message}")
    end

    # Theseus refuses an address without a state or a postal code (its Address validates both, whatever the country), so a known-bad order is failed
    # here at no cost, instead of spending a request, and part of the batch's time limit, on a refusal every time.
    def missing_fields = { "state" => address.state, "postal code" => address.postal_code }.select { |_name, value| value.blank? }.keys

    def post_letter
      @client.create_letter(queue: @queue, address: letter_address, idempotency_key: idempotency_key, recipient_email: User.where(id: @order.user_id).pick(:email),
                            metadata: { battletown_order_id: @order.id, battletown_user_id: @order.user_id, item: @order.prize_key })
    end

    def idempotency_key = "battletown_#{Rails.env}_order_#{@order.id}"

    # Hack Club Auth keeps one name; Theseus wants a first name and, if there is one, a last.
    def letter_address
      first, last = address.recipient_name.to_s.squish.split(" ", 2)
      { first_name: first, last_name: last, line_1: address.line_1, line_2: address.line_2.presence, city: address.city, state: address.state,
        postal_code: address.postal_code, country: address.country }.compact
    end

    def skipped(reason) = Outcome.new(order_id: @order.id, status: :skipped, letter_id: nil, error_code: nil, reason: reason)

    def failed(code, reason) = Outcome.new(order_id: @order.id, status: :failed, letter_id: nil, error_code: code, reason: reason)
  end
end
