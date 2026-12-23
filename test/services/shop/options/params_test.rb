require "test_helper"

# Shop::Options.parse is the only reader of the request's choices: a flat Hash of short keys, nothing else, and never a 500.
class Shop::Options::ParamsTest < ActiveSupport::TestCase
  def params(hash) = ActionController::Parameters.new(hash)

  test "nothing, blank and an empty field are no choices" do
    assert_equal({}, Shop::Options.parse(nil))
    assert_equal({}, Shop::Options.parse(""))
    assert_equal({}, Shop::Options.parse({}))
  end

  test "a flat hash of keys, with an empty value meaning no choice, is kept as strings" do
    assert_equal({ "colour" => "red", "size" => "" }, Shop::Options.parse(params(options: { colour: "red", size: "" })[:options]))
    assert_equal({ "colour" => "red" }, Shop::Options.parse({ colour: "red" }))
  end

  test "an array, a nested hash, a number or a plain word is refused, not dropped" do
    [ [ "red" ], { "colour" => [ "red" ] }, { "colour" => { "x" => "y" } }, { "colour" => 3 }, { "colour" => nil }, "red", 7, true ].each do |bad|
      assert_raises(Shop::OptionsMalformed, bad.inspect) { Shop::Options.parse(bad) }
    end
    assert_raises(Shop::OptionsMalformed) { Shop::Options.parse(params(options: { colour: [ "a" ] })[:options]) }
    assert_raises(Shop::OptionsMalformed) { Shop::Options.parse(params(options: { colour: { x: "y" } })[:options]) }
  end

  test "bad keys and values are refused, so no label or markup can get through as a key" do
    [ { "Colour" => "red" }, { "colour" => "Red" }, { "colour" => "<img src=x>" }, { "col our" => "red" }, { "" => "red" }, { "c" * 41 => "red" },
      { "colour" => "r" * 41 }, { "colour" => "red\n" } ].each do |bad|
      assert_raises(Shop::OptionsMalformed, bad.inspect) { Shop::Options.parse(bad) }
    end
  end

  test "more entries than an item can have groups is refused" do
    seven = (1..7).to_h { |n| [ "g#{n}", "o" ] }
    assert_raises(Shop::OptionsMalformed) { Shop::Options.parse(seven) }
    assert_equal 6, Shop::Options.parse(seven.first(6).to_h).size
  end

  test "the error is a friendly Shop::Error" do
    error = assert_raises(Shop::Error) { Shop::Options.parse([ 1 ]) }
    assert_kind_of Shop::OptionsError, error
    assert_match(/weren't in a form we could read/, error.message)
  end
end
