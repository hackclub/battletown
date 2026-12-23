module Orders
  # The addresses a person can pick from at checkout: the one call the address card makes (stage A2's `GET /shop/addresses`), with no
  # controller, session or view in it. It checks the request names a checkout this person may really make, reuses their live
  # AddressOffer when there is one, and otherwise reads their saved addresses from Hack Club Auth with the token kept at sign-in
  # (HcaCredential) and stores the list as an AddressOffer (encrypted, 15 minutes), which is what Orders::Place and
  # Orders::AttachAddress read when the buyer posts an address id.
  #
  #   result = Orders::AddressOffers.call(user: user, params: { "purpose" => "checkout", "item" => "tshirt", "draft" => key })
  #   result.state      # => :ok, :empty, :unavailable, :reauth, :not_available or :invalid
  #   result.addresses # => [Hca::Address, ...] (primary first; empty unless :ok)
  #
  #   :ok             addresses to choose from (`offer` is the stored AddressOffer; `reused` is true when no call was made)
  #   :empty          Hack Club Auth answered, and there is nothing postable (`skipped` counts addresses it had that lack a street, city, name or country)
  #   :unavailable    Hack Club Auth is slow, down, rate limited or sent something unreadable: try again in a minute
  #   :reauth         no usable credential (signed in before this existed, expired, or Hack Club Auth refused it): sign in again
  #   :not_available  Hack Club Auth does not offer addresses to this app
  #   :invalid        the request does not name a checkout this person may make (never reaches Hack Club Auth)
  #
  # `params` takes `purpose` ("checkout", "sticker", "event_sticker", "change" or "browse"), then `item` and `draft` (checkout) or `order_id` (change). "browse"
  # is the Armoury's "Ship to" list: its offer (draft key "browse") is only read by ShipToController, to learn the chosen address's country. `refresh: true`
  # is the "check again" control: it skips the live offer and asks Hack Club Auth again. The token never leaves this class except as
  # the bearer header of the one call Hca::Me makes, and nothing about an address is logged: only a count.
  class AddressOffers
    FETCH_TIMEOUT = 3 # seconds to connect and to read: it is called from a page, so it must not hang one
    PURPOSES = %w[checkout sticker event_sticker change browse].freeze
    DRAFT_FORMAT = /\A[0-9a-f]{32}\z/

    # What the request resolved to: plain values only. `draft_key` is the AddressOffer key (the idempotency key, "sticker" or "order-<id>").
    Context = Data.define(:purpose, :draft_key, :item_key, :order_id)
    Result = Data.define(:state, :addresses, :skipped, :offer, :context, :reused) do
      def ok? = state == :ok
    end

    def self.call(user:, params:, refresh: false, http: nil, now: Time.current)
      new(user: user, params: params, refresh: refresh, http: http, now: now).call
    end

    # The checked context for a request, or nil when this person may not make it. No lookup is made.
    def self.context_for(user:, params:)
      return nil unless user&.onboarded? && params.respond_to?(:[])

      purpose = text(params, "purpose")
      case purpose
      when "checkout" then checkout_context(user, params)
      when "sticker" then sticker_context(user)
      when "event_sticker" then event_sticker_context(user)
      when "change" then change_context(user, params)
      when "browse" then Context.new(purpose: "browse", draft_key: "browse", item_key: nil, order_id: nil) # the Armoury's "Ship to"
      end
    end

    def initialize(user:, params:, refresh:, http:, now:)
      @user = user
      @params = params
      @refresh = refresh
      @http = http
      @now = now
    end

    def call
      context = self.class.context_for(user: @user, params: @params)
      return result(:invalid) unless context

      unless @refresh
        offer = AddressOffer.live_for(@user, context.draft_key)
        return result(:ok, context: context, offer: offer, addresses: offer.addresses, skipped: offer.skipped, reused: true) if offer&.addresses&.any?
      end

      lookup(context)
    end

    private

    def lookup(context)
      credential = HcaCredential.find_by(user_id: @user.id)
      token = usable_token(credential)
      return finish(:reauth, context) unless token

      found = fetch(token)
      credential.touch_used!(now: @now)
      if found.addresses.empty?
        AddressOffer.where(user_id: @user.id, draft_key: context.draft_key).delete_all # a removed address must not stay pickable
        return finish(:empty, context, skipped: found.skipped)
      end

      offer = store_offer(context, found)
      finish(:ok, context, addresses: offer.addresses, skipped: offer.skipped, offer: offer)
    rescue Hca::LookupError => error
      # A 401 means the token is dead (revoked by the player, or Hack Club Auth forgot it): keep nothing, ask them to sign in again.
      # Only the row this lookup read: a sign-in that finished while we waited has stored a new token in it (a later connected_at).
      forget(credential) if error.code == :unauthorized
      finish({ unauthorized: :reauth, not_available: :not_available }.fetch(error.code, :unavailable), context)
    end

    # Two lookups for one checkout (a double click on "check again", two tabs) can both reach the insert, and the unique index lets one
    # win. The loser's list is just as fresh, so it gets the winner's offer instead of failing the page.
    def store_offer(context, found)
      AddressOffer.store!(user: @user, draft_key: context.draft_key, result: found, now: @now)
    rescue ActiveRecord::RecordNotUnique
      AddressOffer.live_for(@user, context.draft_key) || raise
    end

    def forget(credential)
      HcaCredential.where(id: credential.id, connected_at: credential.connected_at).delete_all
    end

    # The token to use, or nil (then the person is asked to sign in again, which replaces the row). A row that is past its time, marked
    # for sign-in again, or unreadable is left as it is: never used, not deleted.
    def usable_token(credential)
      return nil unless credential

      token = credential.token_or_nil
      token if token && credential.usable?(now: @now)
    end

    def fetch(token)
      return Hca::DevFake.addresses if Hca::DevFake.active?(token)

      Hca::Me.addresses(token, http: @http || Hca::Http.new(open_timeout: FETCH_TIMEOUT, read_timeout: FETCH_TIMEOUT))
    end

    # The outcome of a real lookup (not of a reused offer): counted in analytics and in one log line of numbers.
    def finish(state, context, addresses: [], skipped: 0, offer: nil)
      Analytics.track(:address_loaded, user: @user, outcome: state.to_s)
      Rails.logger.info("Address load: outcome=#{state} count=#{addresses.size} skipped=#{skipped}")
      result(state, context: context, addresses: addresses, skipped: skipped, offer: offer)
    end

    def result(state, context: nil, addresses: [], skipped: 0, offer: nil, reused: false)
      Result.new(state: state, addresses: addresses, skipped: skipped, offer: offer, context: context, reused: reused)
    end

    class << self
      private

      def checkout_context(user, params)
        prize = Prize.find(text(params, "item"))
        draft = text(params, "draft")
        return nil unless prize&.active? && !prize.free_signup? && prize.requires_shipping? && draft.match?(DRAFT_FORMAT)
        return nil if Order.exists?(user_id: user.id, idempotency_key: draft)

        Context.new(purpose: "checkout", draft_key: draft, item_key: prize.key, order_id: nil)
      end

      def sticker_context(user)
        prize = Prize.free_signup
        return nil unless prize&.requires_shipping? && !Order.exists?(user_id: user.id, kind: "signup_sticker") && Shop::StickerUnlock.new(user).unlocked?

        Context.new(purpose: "sticker", draft_key: "sticker", item_key: prize.key, order_id: nil)
      end

      # The ship event's limited sticker: only for someone who has earned it and not claimed it, and only while it is posted.
      def event_sticker_context(user)
        progress = ShipEvents::Progress.for(user)
        return nil unless progress&.state == :earned && progress.prize&.requires_shipping?

        Context.new(purpose: "event_sticker", draft_key: ShipEvents::Claim::DRAFT_KEY, item_key: progress.prize.key, order_id: nil)
      end

      # The order comes from `order_id`, or from the draft key "order-<id>" the page of an order carries.
      def change_context(user, params)
        id = text(params, "order_id").presence || text(params, "draft").delete_prefix("order-")
        return nil unless id.match?(/\A\d{1,12}\z/)

        order = user.orders.find_by(id: id.to_i)
        return nil unless order&.address_changeable?

        Context.new(purpose: "change", draft_key: "order-#{order.id}", item_key: nil, order_id: order.id)
      end

      # Only plain strings are accepted (a nested or array param becomes "").
      def text(params, name) = params[name].is_a?(String) ? params[name].strip : ""
    end
  end
end
