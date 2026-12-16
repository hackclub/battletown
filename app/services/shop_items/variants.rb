# Merges shop items that are versions of one product into one item with a choice (`bin/rails shop:items:variants`, lib/tasks/shop_variants.rake).
# The list is a YAML file in config/shop_variants/ that names, for each item kept, its new name, the group of choices it gets and each choice:
#
#   merges:
#     - into: mouse_black
#       name: "Gaming mouse"
#       description: "A wireless gaming mouse."          # optional: left as it is when not given
#       group: { key: colour, label: Colour, required: true }
#       options:
#         - { key: black, label: Black, from_item: null, coins_delta: 0, was_coins_delta: null, extra_cost_cents: 0 }   # the kept item itself
#         - { key: white, label: White, from_item: mouse_white, coins_delta: 0, was_coins_delta: null, extra_cost_cents: 0 }
#       archive: [ mouse_white ]
#
# Each choice comes from one item (`from_item`, null for the kept item), and its figures are written out in the file so a person reads them before
# they run: the extra coins (that item's price minus the kept one's), the old surcharge while a sale is on (the same with their old prices, null
# when it is not more than the surcharge) and the extra cost to Hack Club in US cents (that item's cost minus the kept one's, which must be one
# flat amount in every region, as ShopOption#extra_cost_cents is the same everywhere). The file is refused when they no longer match the live rows:
# the prices or costs moved since it was written.
#
# Merging, in this order: the choices' pictures are copied from their items first, outside any transaction (read from wherever the item keeps
# its picture, put under a NEW key: an R2 object is never shared between rows); then, in one transaction under row locks, the group and its
# choices are created, the kept item is renamed, everyone whose goal (users.prize_key) is a merged item gets the kept item with that choice
# picked (users.prize_options), and the merged items are archived. Archived items keep their costs and pictures, so their orders still read them;
# orders are never touched. Every change writes the same audit row a staff edit writes (AdminAudit.record_system!, `source: shop:items:variants`)
# plus one `shop_items_merged` row per item kept, with counts only (never a player).
#
# All or nothing: every line is checked first and one problem refuses the whole file. Refused too: the `shop_options` flag off for everyone (the
# merged items would be archived while their choice is not offered), items sent differently (delivery, countries, tier), an item that has
# choices of its own, a group that already exists with other contents. Running the same file again changes nothing: the group is there, the
# names match, the items are archived and no goal names them.
module ShopItems
  module Variants
    # One choice as the file gives it, and whether its item has a picture to copy.
    OptionLine = Data.define(:key, :label, :from_item, :coins_delta, :was_coins_delta, :extra_cost_cents, :picture)

    # One item kept: its key, its group's key, its choices, and what a run changes: the group to create (false when it is already there), the name
    # (and description) to set, the goals to move and the merged items still to archive.
    Line = Data.define(:into, :group_key, :options, :create_group, :rename, :goals_moved, :archive) do
      def change? = create_group || rename || goals_moved.positive? || archive.any?

      # How many pictures a run copies: only for a group it creates.
      def pictures = create_group ? options.count(&:picture) : 0
    end

    # What a run would do: the lines in file order, and the reasons it would refuse (empty when it can go ahead).
    Plan = Data.define(:lines, :problems) do
      def ok? = problems.empty?

      def changes = lines.count(&:change?)
    end

    Refused = Class.new(StandardError)

    SOURCE = "shop:items:variants".freeze
    FLAG_OFF = "The shop_options flag is off for everyone: turn it on at /admin/flipper first (with it off the choices are not offered, and only " \
               "the kept items could be bought)".freeze
    CHANGED = "The shop changed while this ran: nothing written, run it again".freeze
    SHAPE = "needs `into:`, `name:`, `group: { key:, label:, required: }`, an `options:` list of { key:, label:, from_item:, coins_delta:, " \
            "was_coins_delta:, extra_cost_cents: } and an `archive:` list".freeze

    module_function

    # The merges in a file: [{ into:, name:, description:, group: { key:, label:, required: }, options: [{ key:, label:, from_item:, coins_delta:,
    # was_coins_delta:, extra_cost_cents: }], archive: [keys] }]. Raises Refused when the file is missing or is not that shape; the values are
    # checked by `plan`.
    def read(path)
      raise Refused, "No merge list at #{path}" unless path.present? && File.file?(path)

      merges = YAML.safe_load_file(path)&.fetch("merges", nil)
      raise Refused, "#{path} needs a `merges:` list" unless merges.is_a?(Array) && merges.all?(Hash)

      merges.map { |merge| read_merge(path, merge) }
    rescue Psych::Exception => error
      raise Refused, "#{path} is not valid YAML (#{error.message.lines.first&.strip})"
    end

    def read_merge(path, merge)
      group, options, archive = merge.values_at("group", "options", "archive")
      shaped = group.is_a?(Hash) && options.is_a?(Array) && options.all?(Hash) && archive.is_a?(Array)
      raise Refused, "#{path}: #{merge['into'] || '(no into)'} #{SHAPE}" unless shaped

      { into: merge["into"].to_s, name: merge["name"], description: merge["description"],
        group: { key: group["key"].to_s, label: group["label"], required: group["required"] },
        options: options.map do |option|
          { key: option["key"].to_s, label: option["label"], from_item: option["from_item"]&.to_s, coins_delta: option["coins_delta"],
            was_coins_delta: option["was_coins_delta"], extra_cost_cents: option["extra_cost_cents"] }
        end,
        archive: archive.map(&:to_s) }
    end

    # What merging would do, from the rows as they are now. Writes nothing.
    def plan(merges, items: current_items(merges), flag: Features.enabled?(:shop_options))
      problems = []
      problems << FLAG_OFF unless flag
      problems << "The file lists no merges" if merges.empty?
      repeated = merges.flat_map { |merge| [ merge[:into], *merge[:archive] ].uniq }.tally.select { |_, count| count > 1 }.keys
      problems << "Items in more than one merge: #{repeated.join(', ')}" if repeated.any?
      context = context_for(items)
      lines = merges.filter_map do |merge|
        found = merge_problems(merge, items, context)
        problems.concat(found.map { |problem| "#{merge[:into].presence || '(no into)'}: #{problem}" })
        line_for(merge, items, context) if found.empty?
      end
      Plan.new(lines: lines, problems: problems)
    end

    # Merges them: copies the pictures, then checks again under row locks and changes everything, or nothing. Returns the Plan carried out; raises
    # Refused with the problems (or when a picture cannot be copied, or the shop changed between the check and the locks).
    def merge!(merges)
      first = plan(merges)
      raise Refused, first.problems.join("\n") unless first.ok?

      built = {}
      staged = []
      build(first, built, staged)
      ShopItem.transaction do
        items = current_items(merges, lock: true)
        locked = plan(merges, items: items)
        raise Refused, locked.problems.join("\n") unless locked.ok?
        raise Refused, CHANGED unless locked == first

        locked.lines.select(&:change?).each { |line| carry_out(line, merges.find { |merge| merge[:into] == line.into }, items, built.fetch(line.into, [])) }
        locked
      end
    ensure
      ImageStore::Staging.finish!(staged)
    end

    # Everything a plan reads besides the items, in a few queries: { costs: { item id => { region => cents } }, groups: { item id => [groups] },
    # goals: { key => how many users aim at it } }.
    def context_for(items)
      ids = items.values.map(&:id)
      costs = ShopItemCost.where(shop_item_id: ids).pluck(:shop_item_id, :region, :cost_cents)
                          .group_by(&:first).transform_values { |rows| rows.to_h { |_, region, cents| [ region, cents ] } }
      groups = ShopOptionGroup.where(shop_item_id: ids).includes(:options).order(:position, :id).group_by(&:shop_item_id)
      { costs: costs, groups: groups, goals: User.where(prize_key: items.keys).group(:prize_key).count }
    end

    # Every reason one merge can't go ahead, as short sentences.
    def merge_problems(merge, items, context)
      into = items[merge[:into]]
      return [ "not in the shop (no item has this key)" ] if into.nil?
      return [ "is the free signup item, which has no choices" ] if into.free_signup?
      return [ "is archived" ] unless into.active

      found = text_problems(merge) + option_list_problems(merge)
      return found if found.any?

      existing = existing_group(merge, into, context)
      found.concat(group_problems(merge, into, existing, context))
      variants = merge[:options].filter_map { |option| from_key(merge, option) }
      found << "`archive` must list exactly the items merged in (#{variants.join(', ')})" unless merge[:archive].sort == variants.sort
      variants.each { |key| found.concat(variant_problems(key, items[key], into, existing, context)) }
      found.concat(cost_problems(into, context))
      return found if found.any?

      merge[:options].flat_map { |option| figure_problems(merge, option, into, items, context) }
    end

    def text_problems(merge)
      found = []
      name = merge[:name].to_s.squish
      found << "`name` must be 1 to #{ShopItem::NAME_MAX} characters" unless merge[:name].is_a?(String) && name.length.between?(1, ShopItem::NAME_MAX)
      description = merge[:description]
      found << "`description` must be at most #{ShopItem::DESCRIPTION_MAX} characters" unless description.nil? || (description.is_a?(String) && description.squish.length <= ShopItem::DESCRIPTION_MAX)
      group = merge[:group]
      found << "the group's key must be lowercase letters, numbers and underscores" unless group[:key].match?(ShopOptionText::KEY_FORMAT)
      found << "the group's label must be 1 to #{ShopOptionText::LABEL_MAX} characters" unless label?(group[:label])
      found << "the group's `required` must be true or false" unless [ true, false ].include?(group[:required])
      found
    end

    def option_list_problems(merge)
      options = merge[:options]
      found = []
      found << "needs 2 to #{ShopOption::MAX_PER_GROUP} choices" unless options.size.between?(2, ShopOption::MAX_PER_GROUP)
      bad = options.map { |option| option[:key] }.reject { |key| key.match?(ShopOptionText::KEY_FORMAT) }
      found << "choice keys that are not lowercase letters, numbers and underscores: #{bad.join(', ')}" if bad.any?
      found << "a choice's label must be 1 to #{ShopOptionText::LABEL_MAX} characters" unless options.all? { |option| label?(option[:label]) }
      found << "two choices share a key" unless options.map { |option| option[:key] }.uniq.size == options.size
      found << "two choices share a label" if options.all? { |option| label?(option[:label]) } && options.map { |option| option[:label].squish.downcase }.uniq.size != options.size
      own = options.count { |option| from_key(merge, option).nil? }
      found << "needs exactly one choice that is the item itself (`from_item: null`)" unless own == 1
      sources = options.filter_map { |option| from_key(merge, option) }
      found << "two choices come from the same item" unless sources.uniq.size == sources.size
      found
    end

    # The group already on the kept item with this key, or nil.
    def existing_group(merge, into, context) = Array(context[:groups][into.id]).find { |group| group.key == merge[:group][:key] }

    # A group already there must be this file's, exactly (a second run); a new one must fit.
    def group_problems(merge, into, existing, context)
      groups = Array(context[:groups][into.id])
      if existing
        return [] if same_group?(existing, merge)

        return [ "already has a group `#{existing.key}` that is not the one in the file: fix one of them by hand" ]
      end

      found = []
      found << "has #{ShopOptionGroup::MAX_PER_ITEM} groups already" if groups.size >= ShopOptionGroup::MAX_PER_ITEM
      taken = groups.select(&:active).any? { |group| group.label.downcase == merge[:group][:label].to_s.squish.downcase }
      found << "already has an active group labelled #{merge[:group][:label].to_s.squish}" if taken
      found
    end

    # Whether a group on the item is the file's: active, same label and `required`, and exactly its choices, active, with its labels and figures.
    def same_group?(group, merge)
      return false unless group.active && group.label == merge[:group][:label].to_s.squish && group.required == merge[:group][:required]

      options = group.options.to_a
      options.size == merge[:options].size && merge[:options].all? do |wanted|
        option = options.find { |candidate| candidate.key == wanted[:key] }
        option&.active && option.label == wanted[:label].to_s.squish && option.coins_delta == wanted[:coins_delta] &&
          option.was_coins_delta == wanted[:was_coins_delta] && option.extra_cost_cents == wanted[:extra_cost_cents]
      end
    end

    # A merged item must be a different regular item sent exactly like the kept one, with no choices of its own; archived only when the merge was
    # already made (its group is there).
    def variant_problems(key, variant, into, existing, context)
      return [ "#{key} is not in the shop (no item has this key)" ] if variant.nil?
      return [ "#{key} is the kept item: its own choice has `from_item: null`" ] if variant.id == into.id
      return [ "#{key} is the free signup item" ] if variant.free_signup?

      found = []
      different = %i[requires_shipping ships_to blocked_countries higher_value tier].reject { |field| Array(variant.public_send(field)) == Array(into.public_send(field)) }
      found << "#{key} is sent differently from #{into.key} (#{different.join(', ')}): merge only items that differ by the choice alone" if different.any?
      found << "#{key} has choices of its own: merge it by hand" if context[:groups].key?(variant.id)
      found << "#{key} is archived" if !variant.active && existing.nil?
      found
    end

    def cost_problems(into, context)
      context[:costs][into.id].present? ? [] : [ "has no costs: load them first (shop:costs:load), so each choice's extra cost can be checked" ]
    end

    # The file's figures for one choice against what the live rows give.
    def figure_problems(merge, option, into, items, context)
      label = "choice #{option[:key]}"
      coins, was, cost = option.values_at(:coins_delta, :was_coins_delta, :extra_cost_cents)
      return [ "#{label}: `coins_delta` must be a whole number of coins, 0 or more" ] unless coins.is_a?(Integer) && coins >= 0
      return [ "#{label}: `was_coins_delta` must be a whole number of coins or null" ] unless was.nil? || was.is_a?(Integer)
      unless cost.is_a?(Integer) && cost.between?(0, ShopOption::EXTRA_COST_CENTS_MAX)
        return [ "#{label}: `extra_cost_cents` must be a whole number of US cents, 0 to #{ShopOption::EXTRA_COST_CENTS_MAX}" ]
      end

      source = items.fetch(from_key(merge, option) || into.key)
      live_coins = source.coins - into.coins
      return [ "#{label}: #{source.key} costs fewer coins than #{into.key}: keep the cheapest item and merge the others into it" ] if live_coins.negative?

      found = []
      found << "#{label}: the file says coins_delta #{coins}, the live prices give #{live_coins} (the prices moved since it was written)" unless coins == live_coins
      live_was, problem = live_was_delta(source, into, live_coins)
      return found << "#{label}: #{problem}" if problem

      found << "#{label}: the file says was_coins_delta #{was.inspect}, the live old prices give #{live_was.inspect}" unless was == live_was
      live_cost, problem = live_extra_cost(source, into, context)
      return found << "#{label}: #{problem}" if problem

      found << "#{label}: the file says extra_cost_cents #{cost}, the live costs give #{live_cost} (the costs moved since it was written)" unless cost == live_cost
      found
    end

    # [the old surcharge the live rows give (nil when neither item is on sale or it would not be above the surcharge), problem or nil].
    def live_was_delta(source, into, live_coins)
      return [ nil, nil ] if source.was_coins.nil? && into.was_coins.nil?
      return [ nil, "only some of #{into.key} and #{source.key} are on sale: put them all on sale, or none, first" ] if source.was_coins.nil? || into.was_coins.nil?

      was = source.was_coins - into.was_coins
      return [ nil, "#{source.key}'s old price is #{-was} coins below #{into.key}'s" ] if was.negative?
      return [ nil, "#{source.key}'s old surcharge (#{was}) is below its surcharge (#{live_coins}) on sale" ] if was < live_coins

      [ (was > live_coins ? was : nil), nil ]
    end

    # [the extra cost in cents the live costs give, problem or nil]: the difference has to be the same in every region, over the same regions.
    def live_extra_cost(source, into, context)
      kept = context[:costs].fetch(into.id, {})
      costs = context[:costs].fetch(source.id, {})
      return [ nil, "#{source.key} is costed in other regions than #{into.key}" ] unless costs.keys.sort == kept.keys.sort

      differences = kept.to_h { |region, cents| [ region, costs.fetch(region) - cents ] }
      unless differences.values.uniq.one?
        order = ShopItems::Costs::Config.current.regions # the costs come back in no set order, so list them in the file's
        listed = differences.sort_by { |region, _| [ order.index(region) || order.size, region ] }
                            .map { |region, cents| "#{region} #{format('%.2f', cents / 100.0)}" }.join(", ")
        return [ nil, "#{source.key} does not cost one flat amount more than #{into.key} in every region (#{listed}): a choice's extra cost is the same everywhere" ]
      end
      return [ nil, "#{source.key} costs Hack Club less than #{into.key}: keep the cheapest item and merge the others into it" ] if differences.values.first.negative?

      [ differences.values.first, nil ]
    end

    def line_for(merge, items, context)
      into = items.fetch(merge[:into])
      existing = existing_group(merge, into, context)
      options = merge[:options].map do |option|
        source = items.fetch(from_key(merge, option) || into.key)
        OptionLine.new(key: option[:key], label: option[:label].to_s.squish, from_item: from_key(merge, option), coins_delta: option[:coins_delta],
                       was_coins_delta: option[:was_coins_delta], extra_cost_cents: option[:extra_cost_cents], picture: source.image?)
      end
      Line.new(into: into.key, group_key: merge[:group][:key], options: options, create_group: existing.nil?, rename: rename?(merge, into),
               goals_moved: merge[:archive].sum { |key| context[:goals].fetch(key, 0) },
               archive: merge[:archive].select { |key| items.fetch(key).active })
    end

    def rename?(merge, into)
      into.name != merge[:name].squish || (!merge[:description].nil? && into.description != merge[:description].squish)
    end

    # The choices of each group to create, not saved, each with its item's picture copied: { into key => [ShopOption] }, filled into `built`, and
    # every key put to R2 added to `staged` (so the caller's ensure can queue whatever no row ended up using). The one place that reads and puts
    # pictures, before the transaction.
    def build(plan, built, staged)
      plan.lines.select(&:create_group).each do |line|
        built[line.into] = line.options.each_with_index.map do |option, position|
          record = ShopOption.new(key: option.key, label: option.label, coins_delta: option.coins_delta, was_coins_delta: option.was_coins_delta,
                                  extra_cost_cents: option.extra_cost_cents, position: position)
          copy_picture(record, option.from_item || line.into) if option.picture
          staged.concat(record.r2_staged_keys)
          record
        end
      end
    rescue ImageStore::Error => error
      raise Refused, "A picture could not be copied (image storage: #{error.code}): nothing written, run it again"
    end

    # Copies an item's picture onto a new choice: the same WebP and its facts (no re-encode), under a key of its own.
    def copy_picture(record, item_key)
      source = ShopItem.without_content.find_by!(key: item_key)
      bytes = source.image_bytes
      raise Refused, "#{item_key}'s picture could not be read whole: nothing written" unless bytes && Digest::SHA256.hexdigest(bytes) == source.image_sha256

      record.attach_image(ShipImages::Processed.new(content: bytes, width: source.image_width, height: source.image_height,
                                                    byte_size: source.image_byte_size, sha256: source.image_sha256))
    end

    # `items` are the rows the plan was made from, locked; `options` the built choices when the group is new.
    def carry_out(line, merge, items, options)
      into = items.fetch(line.into)
      create_group(line, merge, into, options) if line.create_group
      rename(merge, into) if line.rename
      line.archive.each do |key|
        items.fetch(key).update!(active: false)
        AdminAudit.record_system!(action: "shop_item_archived", subject: items.fetch(key), metadata: { merged_into: into.key, source: SOURCE })
      end
      # Goals on an archived item stay valid (User#prize_still_offered checks only a new pick), so this moves them rather than making them move.
      choices = merge[:options].to_h { |option| [ from_key(merge, option), option[:key] ] }.except(nil)
      choices.each { |key, option_key| User.where(prize_key: key).update_all(prize_key: into.key, prize_options: { line.group_key => option_key }, updated_at: Time.current) }
      AdminAudit.record_system!(action: "shop_items_merged", subject: into,
                                metadata: { group_key: line.group_key, options_count: line.options.size, pictures_count: line.pictures,
                                            goals_moved_count: line.goals_moved, archived_count: line.archive.size, group_created: line.create_group,
                                            retitled: line.rename, source: SOURCE })
    end

    def create_group(line, merge, into, options)
      position = ShopOptionGroup.where(shop_item_id: into.id).maximum(:position).then { |highest| highest ? highest + 1 : 0 }
      group = ShopOptionGroup.create!(shop_item: into, key: line.group_key, label: merge[:group][:label].to_s.squish, required: merge[:group][:required], position: position)
      AdminAudit.record_system!(action: "shop_option_group_created", subject: group,
                                metadata: { shop_item_key: into.key, group_key: group.key, required: group.required, source: SOURCE })
      options.each do |option|
        option.group = group
        option.save!
        details = { shop_item_key: into.key, group_key: group.key, option_key: option.key, coins_delta: option.coins_delta,
                    extra_cost_cents: option.extra_cost_cents, picture: option.image?, source: SOURCE }
        details[:was_coins_delta] = option.was_coins_delta unless option.was_coins_delta.nil?
        AdminAudit.record_system!(action: "shop_option_created", subject: option, metadata: details)
      end
    end

    def rename(merge, into)
      changes = { name: merge[:name].squish }
      changes[:description] = merge[:description].squish unless merge[:description].nil?
      into.update!(changes)
      changed = into.saved_changes.keys & %w[name description]
      AdminAudit.record_system!(action: "shop_item_updated", subject: into, metadata: { changed: changed.join(" "), source: SOURCE }) if changed.any?
    end

    # The item a choice comes from, nil for the kept item itself.
    def from_key(merge, option) = (option[:from_item] unless option[:from_item].blank? || option[:from_item] == merge[:into])

    def label?(text) = text.is_a?(String) && text.squish.length.between?(1, ShopOptionText::LABEL_MAX)

    # { key => ShopItem } for every key in the file (no picture bytes). Locked FOR UPDATE inside merge!.
    def current_items(merges, lock: false)
      keys = merges.flat_map { |merge| [ merge[:into], *merge[:archive], *merge[:options].filter_map { |option| option[:from_item] } ] }.uniq
      scope = ShopItem.without_content.where(key: keys).order(:id)
      (lock ? scope.lock : scope).index_by(&:key)
    end
  end
end
