# Items that are versions of one product, merged into one item with a choice, from a file in config/shop_variants/ (ShopItems::Variants). A DRY RUN
# unless APPLY=1: it prints what would change and writes nothing.
#
#   bin/rails shop:items:variants FILE=config/shop_variants/2026-12.yml          # prints each item kept, its choices and what a run changes
#   bin/rails shop:items:variants FILE=config/shop_variants/2026-12.yml APPLY=1  # merges them, all or nothing, audited
#
# A refused file (the shop_options flag off, an unknown or archived key, items sent differently, figures that no longer match the live prices or
# costs, a group already there with other contents) prints each reason and exits 1 without changing anything. Prints keys and counts only: one
# line per choice, then one per item kept, and `changes=` counts the items kept that change.
namespace :shop do
  namespace :items do
    desc "Merge items that are versions of one product into one item with a choice (FILE=config/shop_variants/....yml). Dry run unless APPLY=1"
    task variants: :environment do
      apply = ENV["APPLY"] == "1"
      merges = ShopItems::Variants.read(ENV["FILE"])
      plan = apply ? ShopItems::Variants.merge!(merges) : ShopItems::Variants.plan(merges)
      raise ShopItems::Variants::Refused, plan.problems.join("\n") unless plan.ok?

      plan.lines.each do |line|
        line.options.each do |option|
          puts "shop:items:variants into=#{line.into} option=#{line.group_key}/#{option.key} from=#{option.from_item || line.into} " \
               "coins_delta=#{option.coins_delta} was=#{option.was_coins_delta || '-'} extra_cost_cents=#{option.extra_cost_cents} picture=#{option.picture}"
        end
        state = line.change? ? (apply ? "merged" : "would_merge") : "unchanged"
        puts "shop:items:variants into=#{line.into} group=#{line.group_key} group_created=#{line.create_group} pictures=#{line.pictures} " \
             "renamed=#{line.rename} goals_moved=#{line.goals_moved} archived=#{line.archive.join(',').presence || '-'} #{state}"
      end
      puts "shop:items:variants #{apply ? 'APPLIED' : 'DRY RUN (nothing written; add APPLY=1 to write)'} merges=#{plan.lines.size} changes=#{plan.changes}"
    rescue ShopItems::Variants::Refused => error
      error.message.each_line { |line| puts "shop:items:variants REFUSED #{line.chomp}" }
      puts "shop:items:variants nothing written"
      exit 1
    end
  end
end
