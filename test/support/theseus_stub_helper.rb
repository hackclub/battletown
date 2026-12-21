require_relative "fake_theseus"
require_relative "sticker_helper"
require_relative "orders_helper"

# Everything the Theseus tests share: a loopback stand-in for Theseus (never the real one), the environment pointing at it with a known key, and
# sticker orders (the letter mail) with or without an address. The check after every test is that nothing but a POST to a letter queue was sent.
module TheseusStubHelper
  extend ActiveSupport::Concern

  included do
    include StickerTestHelper
    include OrdersTestHelper

    setup do
      @theseus = FakeTheseus.new
      ENV["THESEUS_API_KEY"] = FakeTheseus::KEY
      ENV["THESEUS_URL"] = @theseus.url
      ENV.delete("THESEUS_QUEUE")
    end

    teardown do
      violations = @theseus.violations
      @theseus.stop
      assert_empty violations.map { |request| "#{request.verb} #{request.path}" }, "Theseus may only be sent a POST to a letter queue"
    end
  end

  # A free-sticker order (the letter mail) for a new person, with the shipping address checkout would have copied in unless `address: false`.
  def sticker_order(address: true, name: "Pat Example", email: "pat@example.com", **address_fields)
    user = build_user
    user.update_columns(email: email)
    order = Shop::ClaimSticker.call(user: unlock_sticker!(user))
    give_address!(order, recipient_name: name, **address_fields) if address
    order
  end

  def letter_body(index = -1) = @theseus.letters.fetch(index).fetch(:body)
end
