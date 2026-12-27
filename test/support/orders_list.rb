# The list of a player's orders is the "Your orders" pop-up (orders/_dialog), not a page: GET /shop/orders answers only the pop-up's Turbo Frame
# request (anything else redirects to /dashboard?orders=1). Integration tests that read the list ask for it the way the pop-up does.
module OrdersList
  FRAME_HEADERS = { "Turbo-Frame" => "orders" }.freeze

  def get_orders_list
    get orders_path, headers: FRAME_HEADERS
  end
end
