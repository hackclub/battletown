require "test_helper"
require_relative "../../support/ship_events_helper"

# The sticker has one name in two lengths (ShipEvents::STICKER_SHORT, STICKER_LONG, PRIZE_NAME). Every place that writes it comes from there.
class ShipEventsNamesTest < ActiveSupport::TestCase
  include ShipEventsHelper

  test "the constants are one name in two lengths" do
    assert_equal "limited sticker", ShipEvents::STICKER_SHORT
    assert_equal "limited-edition Battletown sticker", ShipEvents::STICKER_LONG
    assert_equal ShipEvents::STICKER_LONG.sub(/\A./, &:upcase), ShipEvents::PRIZE_NAME
    assert_equal "Limited-edition sticker", ShipEvents::STICKER_TAG
  end

  test "the migration's placeholder prize and the seeds carry the same name and description" do
    migration = Rails.root.join("db/migrate/20261217140000_create_ship_events.rb").read
    assert_includes migration, "'#{ShipEvents::PRIZE_NAME}'"
    assert_includes migration, ShipEvents::PRIZE_DESCRIPTION
    seeds = Rails.root.join("db/seeds.rb").read
    assert_includes seeds, "ShipEvents::PRIZE_NAME"
  end

  test "the claim creates an order named like the prize" do
    prize = ensure_event_prize!
    assert_equal ShipEvents::PRIZE_NAME, prize.name
  end

  test "no view or service spells the sticker another way" do
    hits = Dir[Rails.root.join("app/**/*.{rb,erb}")].reject { |file| file.end_with?("app/services/ship_events.rb") }.flat_map do |file|
      File.read(file).scan(/[Ll]imited edition (?:Battletown )?sticker/).map { |match| "#{file}: #{match}" }
    end
    assert_empty hits
  end
end
