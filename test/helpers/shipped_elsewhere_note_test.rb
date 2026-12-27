require "test_helper"

class ShippedElsewhereNoteTest < ActionView::TestCase
  include ShipsHelper

  def note_for(programs)
    original = Ships::ShippedElsewhere.method(:programs)
    Ships::ShippedElsewhere.define_singleton_method(:programs) { |*| programs }
    shipped_elsewhere_note(Object.new, Object.new)
  ensure
    Ships::ShippedElsewhere.define_singleton_method(:programs, original)
  end

  test "names one program" do
    assert_equal "Time you shipped to Terra isn't counted here.", note_for([ "Terra" ])
  end

  test "names two programs with and" do
    assert_equal "Time you shipped to Terra and Crescent isn't counted here.", note_for([ "Terra", "Crescent" ])
  end

  test "names three programs with a list" do
    assert_equal "Time you shipped to Terra, Crescent, and Cupid isn't counted here.", note_for([ "Terra", "Crescent", "Cupid" ])
  end

  test "says nothing when nothing was trimmed" do
    assert_nil note_for([])
  end
end
