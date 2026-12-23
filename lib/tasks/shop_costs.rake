# What shop items cost Hack Club, from a file in config/shop_costs/ (ShopItems::CostsLoad). A DRY RUN unless APPLY=1: it prints what would change
# and writes nothing.
#
#   bin/rails shop:costs:load FILE=config/shop_costs/2026-12-08.yml          # prints each item: what changes, its blended cost and suggested price
#   bin/rails shop:costs:load FILE=config/shop_costs/2026-12-08.yml APPLY=1  # loads it, all or nothing, audited
#
# A refused file (an unknown key, a region that doesn't exist, a cost that is not a dollar amount, a code that is not a country) prints each
# reason and exits 1 without changing anything. Prices of existing items are not changed: that is shop:sale:apply.
namespace :shop do
  namespace :costs do
    desc "Load shop item costs per region, where they can't be sent and the tier (FILE=config/shop_costs/....yml). Dry run unless APPLY=1"
    task load: :environment do
      apply = ENV["APPLY"] == "1"
      data = ShopItems::CostsLoad.read(ENV["FILE"])
      plan = apply ? ShopItems::CostsLoad.load!(data) : ShopItems::CostsLoad.plan(data)
      raise ShopItems::CostsLoad::Refused, plan.problems.join("\n") unless plan.ok?

      plan.lines.each do |line|
        state = line.change? ? (apply ? line.status.to_s : "would_#{line.status}") : "unchanged"
        blend = line.blend_cents ? format("%.2f", line.blend_cents / 100.0) : "-"
        puts "shop:costs:load key=#{line.key} #{state} regions=#{line.regions.join(',').presence || '-'} ships_to_changed=#{line.ships_to_changed} " \
             "blocked_changed=#{line.blocked_changed} higher_value_changed=#{line.higher_value_changed} blend_usd=#{blend} coins=#{line.coins || '-'} suggested=#{line.suggested_coins || '-'}"
      end
      puts "shop:costs:load #{apply ? 'APPLIED' : 'DRY RUN (nothing written; add APPLY=1 to write)'} items=#{plan.lines.size} changes=#{plan.lines.count(&:change?)}"
    rescue ShopItems::CostsLoad::Refused => error
      error.message.each_line { |line| puts "shop:costs:load REFUSED #{line.chomp}" }
      puts "shop:costs:load nothing written"
      exit 1
    end
  end
end
