module Admin
  # The staff order queue and one order's page. The queue shows requested orders first, with a tab per status (and its count), a
  # search by item name or order number, the age of each order and an "Overdue" chip. The order page has its history, staff notes
  # and only the actions that are legal for its status (hold, release, ship, fulfil, cancel, refund, tracking, note); each is an
  # Orders::* service call under the row locks, so a double click or a second admin changes nothing twice. Cancel and refund ask
  # for a reason code and a typed confirmation. The CSV export is a POST (Orders::CsvExport), audited, capped and streamed.
  # Shows the person's display name, Slack id and verification status (staff need them to arrange delivery over Slack). A physical
  # order's shipping address is shown as country and city only; the full address opens through `reveal_address` (a POST that
  # writes the audit trail first, shows it on that one response, and is never in a list, the CSV, a message or a log).
  class OrdersController < BaseController
    LIMIT = 200
    SEARCH_MAX = 60
    TABS = Order::STATUSES
    CONFIRM_WORDS = { "cancel" => "cancel", "refund" => "refund" }.freeze
    NOTICES = { hold: "Put on hold. The buyer still sees Requested.", release: "Taken off hold.", ship: "Marked shipped.", fulfil: "Marked fulfilled.",
                cancel: "Canceled.", refund: "Refunded.", note: "Note added.", tracking: "Tracking saved.", options: "Choices saved.",
                paid: "Saved what Hack Club paid." }.freeze
    # Why a Theseus batch stopped before the end of the list (Orders::TheseusBatch#stopped_because), in the words staff read.
    STOPPED_TEXT = { "time_limit" => "It stopped at the time limit: press the button again for the rest.",
                     "not_configured" => "Theseus isn't set up on this server (THESEUS_API_KEY is missing).",
                     "misconfigured" => "A Theseus setting (THESEUS_URL or THESEUS_QUEUE) is not valid.",
                     "unauthorized" => "Theseus refused our API key (revoked, or not allowed to post to this queue).",
                     "queue_not_found" => "Theseus has no queue with that name (check THESEUS_QUEUE and make the queue in Theseus's back office).",
                     "connection_failed" => "Theseus could not be reached.", "connection_lost" => "The connection to Theseus broke part-way.",
                     "timeout" => "Theseus did not answer in time.", "server_error" => "Theseus had an error.",
                     "unreadable_answer" => "Theseus's answer could not be read.", "unexpected_status" => "Theseus answered something unexpected.",
                     "unexpected" => "Something went wrong part-way (the server log has the error class)." }.freeze

    before_action :set_order, only: %i[show options hold release ship fulfil cancel refund tracking note paid reveal_address]

    def index
      @filters = filters
      @counts = Order.group(:status).count
      @orders = filtered(Order.all).includes(:user, :address, :current_option_selections).queue_order.limit(LIMIT).to_a
      @waiting_count = @counts.fetch("requested", 0)
      @on_hold_count = @counts.fetch("on_hold", 0)
      @letter_mail = Orders::TheseusBatch.counts
      @theseus_problem = Theseus::Client.problem
    end

    def show
      load_show
    end

    # The buyer's choices (colour, size), changed by staff while the order is unsent. A dearer total charges the buyer, so the extra needs the
    # confirm tick; a cheaper one gives the difference back. The service parses `options`, checks the revision and the price and writes the
    # order's history and the audit row. A bad or stale form is a message, never a 500.
    def options
      act(:options) do |order|
        Orders::ChangeOptions.call(order: order, by: current_user, as: :staff, options: params[:options], expected_revision: params[:expected_revision],
                                   expected_coins: params[:expected_coins].presence, confirm_extra: params[:confirm_extra], note: text(:note))
      end
    end

    # How many unsent (or, by choice, sent) orders hold each combination of choices for one item: "12 x Black / M". Counts only, no names.
    def pick_list
      @items = ShopItem.without_content.in_order.where(id: ShopOptionGroup.select(:shop_item_id)).to_a
      @status = text(:status).presence_in(Order::STATUSES)
      return unless params[:item].present?

      @item = ShopItem.without_content.find_by(key: text(:item))
      return redirect_to(pick_list_admin_orders_path, alert: "That item isn't in the shop list.", status: :see_other) unless @item

      @items << @item unless @items.include?(@item) # an item with no groups (all its orders are "No choices made") still shows as the one chosen
      @list = Orders::PickList.call(item_key: @item.key, statuses: (@status ? [ @status ] : nil))
    end

    def hold = act(:hold) { |order| Orders::Hold.call(**args(order)) }

    def release = act(:release) { |order| Orders::Release.call(**args(order)) }

    def fulfil = act(:fulfil) { |order| Orders::Fulfil.call(**args(order)) }

    def ship = act(:ship) { |order| Orders::Ship.call(**args(order), tracking: tracking_params, address_override_reason: override_reason) }

    def cancel = act(:cancel, confirm: true) { |order| Orders::Cancel.call(**args(order)) }

    def refund = act(:refund, confirm: true) { |order| Orders::Refund.call(**args(order)) }

    def tracking = act(:tracking) { |order| Orders::UpdateTracking.call(order: order, by: current_user, tracking: tracking_params) }

    def note = act(:note) { |order| Orders::AddNote.call(order: order, by: current_user, note: text(:note)) }

    def paid = act(:paid) { |order| Orders::RecordPaid.call(order: order, by: current_user, dollars: text(:paid_usd)) }

    # POST, not GET: opening a person's full address is a read of personal data, so it needs the CSRF token, is limited per staff
    # member (rack_attack.rb) and writes the audit row and the order's history entry (ids only, never the address) BEFORE the page
    # with the address is built. The address is on this one response (Cache-Control: no-store from the base controller) and nowhere else.
    def reveal_address
      address = OrderAddress.find_by(order_id: @order.id)
      return redirect_to(admin_order_path(@order), alert: "There is no address on file for this order.", status: :see_other) unless address

      Order.transaction do
        AdminAudit.record!(actor: current_user, action: "order_address_revealed", subject: @order, metadata: { order_id: @order.id })
        OrderEvent.create!(order: @order, actor: current_user, actor_kind: "staff", action: "address_revealed", from_status: @order.status, to_status: @order.status)
      end
      @revealed = address
      load_show
      render :show
    end

    # "Send letter mail to Theseus": every waiting letter-mail order (today the free sticker) becomes one letter in Theseus's batch queue and is
    # marked fulfilled (Orders::TheseusBatch, which audits the run; each order's own history line and audit row say who and how). It works for
    # up to a time limit and says how many are left, so a long queue is a few clicks. A refused order stays requested and is listed in the Theseus
    # panel (flash `Orders::TheseusBatch::FLASH`, which stays on the page instead of fading like a toast).
    def send_to_theseus
      if (problem = Theseus::Client.problem)
        return redirect_to(admin_orders_path(filters.compact), alert: "Theseus isn't set up on this server (#{problem}), so nothing was sent.", status: :see_other)
      end

      flash_for_batch(Orders::TheseusBatch.call(by: current_user))
      redirect_to admin_orders_path(filters.compact), status: :see_other
    rescue Theseus::Error => error # the client refused its settings before anything was sent
      redirect_to admin_orders_path(filters.compact), alert: "Theseus isn't set up on this server (#{error.reason}), so nothing was sent.", status: :see_other
    end

    # POST, not GET: an export is a bulk read of personal-adjacent data, so it needs the CSRF token, and the audit row is written
    # before the first byte is sent.
    def export
      export = Orders::CsvExport.new(scope: filtered(Order.all).queue_order, include_contact: params[:include_contact] == "1")
      AdminAudit.record!(actor: current_user, action: "order_exported", subject: [ "orders", 0 ],
                         metadata: export.audit_metadata(filters).compact)
      response.headers["Content-Type"] = "text/csv; charset=utf-8"
      response.headers["Content-Disposition"] = %(attachment; filename="orders-#{Time.current.utc.strftime('%Y%m%d-%H%M')}.csv")
      response.headers["Last-Modified"] = Time.current.httpdate # no buffering by the ETag middleware
      response.headers["X-Accel-Buffering"] = "no"
      self.response_body = export.each_line
    end

    private

    def set_order = @order = Order.includes(:user, :address).find(params[:id])

    def load_show
      @events = @order.events.includes(:actor).newest_first.to_a
      @actions = Orders::StateMachine.actions_for(@order.status, "staff")
      load_options
    end

    # The choices panel: what the order holds, how it changed, and the change form while an unsent order can still be changed (and the flag is on).
    def load_options
      @option_history = Orders::OptionHistory.new(@order)
      @options_changeable = @order.options_changeable_by?("staff")
      @options_form = Shop::Options::Form.for_order(@order) if @options_changeable && Features.enabled?(:shop_options)
      @show_options = @order.options? || @option_history.any? || @options_form&.offered?
    end

    def override_reason = params[:address_override] == "1" ? text(:address_override_reason) : nil

    # What a batch did, in the staff member's words: a notice for what went, an alert (a toast) saying something needs a person, and the list of the
    # orders that did not go, kept on the page in the Theseus panel (it carries Theseus's reasons, which a nine-second toast would lose).
    def flash_for_batch(summary)
      parts = []
      parts << "Sent #{helpers.pluralize(summary.sent, 'letter')} to Theseus and marked #{summary.sent == 1 ? 'it' : 'them'} fulfilled." if summary.sent.positive?
      parts << "#{helpers.pluralize(summary.already_there, 'order')} had a letter in Theseus already and #{summary.already_there == 1 ? 'was' : 'were'} marked fulfilled." if summary.already_there.positive?
      parts << "Nothing was waiting." if parts.empty? && summary.failures.empty? && !summary.stopped?
      problems = []
      problems << STOPPED_TEXT.fetch(summary.stopped_because, "It stopped (#{summary.stopped_because}).") if summary.stopped?
      problems << "#{helpers.pluralize(summary.failures.size, 'order')} could not be sent and #{summary.failures.size == 1 ? 'is' : 'are'} still requested: see the list below." if summary.failures.any?
      problems << "#{summary.left} more #{summary.left == 1 ? 'is' : 'are'} still waiting." if summary.left.positive? && summary.stopped_because == "time_limit"
      flash[:notice] = parts.join(" ") if parts.any?
      flash[:alert] = problems.join(" ") if problems.any?
      flash[Orders::TheseusBatch::FLASH] = failure_lines(summary.failures) if summary.failures.any?
    end

    # One line per failed order, at most FAILURES_SHOWN of them (a flash lives in a cookie), saying what to do about it.
    def failure_lines(failures)
      shown = failures.first(Orders::TheseusBatch::FAILURES_SHOWN).map do |failure|
        advice = Orders::TheseusBatch::ADDRESS_CODES.include?(failure.error_code) ? "ask the buyer to change the address, or put the order on hold or cancel it" : "press the button again"
        "Order ##{failure.order_id}: #{failure.reason.presence || failure.error_code.tr('_', ' ')}. To fix: #{advice}."
      end
      more = failures.size - shown.size
      more.positive? ? shown + [ "and #{more} more." ] : shown
    end

    def args(order) = { order: order, by: current_user, as: :staff, reason_code: text(:reason_code), note: text(:note) }

    # One shape for every write: check the typed confirmation where one is needed, call the service, say what happened.
    def act(name, confirm: false)
      return refuse(name, "Type #{CONFIRM_WORDS.fetch(name.to_s).upcase} in the box to confirm.") if confirm && !confirmed?(name)

      result = yield @order
      redirect_to admin_order_path(@order), notice: result.changed? ? NOTICES.fetch(name) : "Nothing changed: the order was already there.", status: :see_other
    rescue Shop::Error => error
      refuse(name, error.message)
    end

    # A refused write comes back as the order page (422) with the message and what was typed in that one form, so the staff member fixes the
    # field instead of typing it all again. The choices form has its own page state, so a refusal there still redirects.
    def refuse(name, message)
      return redirect_to(admin_order_path(@order), alert: message, status: :see_other) if name == :options

      @typed = { form: name.to_s, values: typed_values }
      flash.now[:alert] = message
      @order.reload # a refused service call may have left the record half changed in memory
      load_show
      render :show, status: :unprocessable_content
    end

    def typed_values
      { note: text(:note), reason_code: text(:reason_code), confirm: text(:confirm), tracking: tracking_params, paid_usd: text(:paid_usd),
        address_override: params[:address_override] == "1", address_override_reason: text(:address_override_reason) }
    end

    def confirmed?(name) = text(:confirm).strip.casecmp?(CONFIRM_WORDS.fetch(name.to_s))

    def tracking_params
      raw = params[:tracking]
      return {} unless raw.respond_to?(:permit)

      raw.permit(:carrier, :number, :label).to_h.transform_values { |value| value.is_a?(String) ? value : "" }
    end

    # Only whitelisted values survive (anything else, arrays and hashes included, falls back to "no filter").
    def filters
      { status: text(:status).presence_in(Order::STATUSES), kind: text(:kind).presence_in(Order::KINDS), q: text(:q).squish.first(SEARCH_MAX).presence }
    end

    def filtered(scope)
      current = filters
      scope = scope.where(status: current[:status]) if current[:status]
      scope = scope.where(kind: current[:kind]) if current[:kind]
      scope = search(scope, current[:q]) if current[:q]
      scope
    end

    # The item name, a choice or group name, or the order number: Orders::Search.
    def search(scope, term) = Orders::Search.call(scope, term)

    def text(name) = params[name].is_a?(String) ? params[name] : ""
  end
end
