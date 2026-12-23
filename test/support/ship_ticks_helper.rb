# A ship is only sent with its ticks (README, playable link, and the screenshot when there is one): the server refuses a submit without them, whether
# the form sent the boxes or not. So that every test that sends a ship need not spell the ticks out, a request that submits (`ship_action: "submit"`) and
# says nothing about `confirm` has them all ticked. A test that is about the ticks sends its own `confirm`, or runs inside `without_ship_ticks`.
module ShipTicksHelper
  ALL_TICKS = { readme: "1", playable: "1", shots: "1" }.freeze

  def without_ship_ticks
    @ship_ticks_off = true
    yield
  ensure
    @ship_ticks_off = false
  end

  %i[post patch put].each do |verb|
    define_method(verb) do |path, **kwargs|
      params = kwargs[:params]
      if !@ship_ticks_off && params.is_a?(Hash) && params[:ship_action].to_s == "submit" && !params.key?(:confirm)
        kwargs = kwargs.merge(params: params.merge(confirm: ALL_TICKS))
      end
      super(path, **kwargs)
    end
  end
end
