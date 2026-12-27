# Operator tools for the shop catalogue (app/services/shop_items/**).
namespace :shop_items do
  desc "Add the default items from config/prizes.yml that are missing from the shop; never changes an existing item"
  task import: :environment do
    puts "shop_items:import added=#{ShopItems::Seed.call} total=#{ShopItem.count}"
  end

  desc "Check that every order's coins equal its item price plus its choices, and match the coin ledger. Read-only; prints order ids only; exits 1 on a mismatch"
  task check_options: :environment do
    result = Orders::OptionsCheck.call
    result.problems.each { |problem| puts "shop_items:check_options order=#{problem.order_id} #{problem.kind} expected=#{problem.expected} actual=#{problem.actual}" }
    puts "shop_items:check_options checked=#{result.checked} problems=#{result.problems.size}"
    exit 1 unless result.ok?
  end
end
