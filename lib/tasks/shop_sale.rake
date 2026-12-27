# A shop sale from a price list (ShopItems::Sale). Both tasks are a DRY RUN unless APPLY=1: they print what would change and write nothing.
#
#   bin/rails shop:sale:apply FILE=config/shop_sales/2026-12.yml          # prints each item (and choice): key, coins now, coins after, was
#   bin/rails shop:sale:apply FILE=config/shop_sales/2026-12.yml APPLY=1  # puts them on sale, all or nothing, audited
#   bin/rails shop:sale:end                                               # prints every item and choice on sale and the price it goes back to
#   bin/rails shop:sale:end APPLY=1                                       # ends every sale, all or nothing, audited
#
# A refused list (an unknown key, an archived item or choice, the free item, a price not below the current one, an out-of-date `from`) prints each
# reason and exits 1 without changing anything. Prints keys and coins only: one line per item, then one per choice of it the list names (or, when
# ending, per choice on sale), and `changes=` counts the rows changed, items and choices.
namespace :shop do
  namespace :sale do
    print_plan = lambda do |task, plan, apply|
      state = ->(changed) { changed ? (apply ? "changed" : "would_change") : "unchanged" }
      plan.lines.each do |line|
        puts "#{task} key=#{line.key} coins=#{line.coins} new_coins=#{line.new_coins} was=#{line.new_was_coins || '-'} #{state.call(line.item_change?)}"
        line.options.each do |option|
          puts "#{task} key=#{line.key} option=#{option.group_key}/#{option.option_key} coins_delta=#{option.coins_delta} " \
               "new_coins_delta=#{option.new_coins_delta} was=#{option.new_was_coins_delta || '-'} #{state.call(option.change?)}"
        end
      end
      puts "#{task} #{apply ? 'APPLIED' : 'DRY RUN (nothing written; add APPLY=1 to write)'} items=#{plan.lines.size} changes=#{plan.changes}"
    end

    desc "Put the items in a price list on sale (FILE=config/shop_sales/....yml). Dry run unless APPLY=1"
    task apply: :environment do
      apply = ENV["APPLY"] == "1"
      list = ShopItems::Sale.read(ENV["FILE"])
      plan = apply ? ShopItems::Sale.start!(list) : ShopItems::Sale.plan_start(list)
      raise ShopItems::Sale::Refused, plan.problems.join("\n") unless plan.ok?

      print_plan.call("shop:sale:apply", plan, apply)
    rescue ShopItems::Sale::Refused => error
      error.message.each_line { |line| puts "shop:sale:apply REFUSED #{line.chomp}" }
      puts "shop:sale:apply nothing written"
      exit 1
    end

    desc "End every sale: each item and choice on sale goes back to its old price. Dry run unless APPLY=1"
    task end: :environment do
      apply = ENV["APPLY"] == "1"
      plan = apply ? ShopItems::Sale.end! : ShopItems::Sale.plan_end
      print_plan.call("shop:sale:end", plan, apply)
    end
  end
end
