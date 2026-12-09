module Shop
  # The Armoury's "Ship to": which of the player's addresses the shop is showing items for. Only the Hack Club Auth id of the address and its
  # country code are kept, in the session (never the address itself), and the country always comes from the server's own copy of the address
  # (an AddressOffer), never from the browser. The grid shows only items that can be sent to that country (Prize#ships_to?); checkout starts on
  # that address. A player who has not chosen yet starts on their primary address, else the only one, once the list loads.
  #
  #   Shop::ShipTo.country(session)                       # => "GB" or nil
  #   Shop::ShipTo.address_id(session)                    # => "addr_..." or nil
  #   Shop::ShipTo.settle(session, addresses)             # the chosen id still listed, else the default; remembers it; true when the country changed
  #   Shop::ShipTo.choose(session, user, address_id)      # from the dropdown: looked up in the player's own list; false when it is not there
  module ShipTo
    KEY = :ship_to
    DRAFT = "browse".freeze

    module_function

    def country(session) = stored(session)&.fetch("country", nil)

    def address_id(session) = stored(session)&.fetch("id", nil)

    # Keeps the stored choice when it is still one of `addresses`, else falls back to the primary address (or the only one). Returns the id
    # now chosen (nil when none could be) and whether the country is different from before, so the grid knows to redraw.
    def settle(session, addresses)
      chosen = addresses.find { |address| address.id == address_id(session) } || addresses.find(&:primary) || (addresses.first if addresses.one?)
      return [ nil, false ] unless chosen

      [ chosen.id, remember(session, chosen) ]
    end

    # The dropdown's choice. The list is the player's live "browse" offer; when a checkout has replaced it since (one offer per person), it is
    # loaded again (Orders::AddressOffers). False when the id is not one of their addresses.
    def choose(session, user, address_id)
      offer = AddressOffer.live_for(user, DRAFT) || Orders::AddressOffers.call(user: user, params: { "purpose" => "browse" }).offer
      address = offer&.find_address(address_id.to_s)
      return false unless address

      remember(session, address)
      true
    end

    # Stores the address's id and country. True when the country changed.
    def remember(session, address)
      before = country(session)
      session[KEY] = { "id" => address.id, "country" => address.country }
      before != address.country
    end

    def stored(session)
      value = session[KEY]
      value if value.is_a?(Hash) && value["country"].to_s.match?(/\A[A-Z]{2}\z/)
    end
  end
end
