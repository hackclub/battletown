# A player's goal as the pages show it: the prize they are saving for (users.prize_key) with the choices they aimed at (users.prize_options, a
# { group key => option key } map), read from the per-request catalogue. Shaped like Prize where the pages read a prize (key, name, emoji, coins,
# hours, hours_text, image, cutout_image, on_sale?), so the dashboard, the pace slider and the Change goal pop-up take it unchanged. Prize itself is
# never doctored: its `coins` stays the item's base price everywhere else.
#
#   user.goal.coins       the base price, plus each pick's surcharge, plus the cheapest choice of each required group not picked yet
#   user.goal.name        "Steam gift card ($100)": the item's name with the picks' labels, or just the name with none
#   user.goal.image       the picked choice's picture (the first group, in staff order, whose pick has one), else the item's
#
# It never raises and never refuses: a pick that no longer resolves (an archived choice or group, a group the item no longer offers, the `shop_options`
# flag off) is dropped, and that group counts as if nothing were picked in it. Staff changing a surcharge moves the goal with it; nothing is
# remembered (unlike an order). What a purchase costs is still decided from fresh rows by Shop::Options::Resolver.
class Goal
  attr_reader :prize

  delegate :key, :description, :emoji, :tier, :free_signup?, :active?, :requires_shipping?, to: :prize

  # nil for no prize.
  def self.for(prize, picks) = (new(prize, picks) if prize)

  def initialize(prize, picks)
    @prize = prize
    @form = Shop::Options::Form.for_item(prize, picks: usable(picks))
  end

  # The picks that still resolve, { group key => option key }: what a form preselects and what "Update goal" compares with.
  def picks = @form.picks

  # The labels of what is picked, in group order ("$100", "White").
  def choices = @form.chosen_options.map(&:label)

  def item_name = prize.name

  def name = choices.empty? ? prize.name : "#{prize.name} (#{choices.join(', ')})"

  def coins = @form.floor_total

  def hours = Prize.hours_for(coins)

  def hours_text = Prize.hours_text_for(coins)

  def image = @form.image || prize.image

  def cutout_image = @form.cutout_image || prize.cutout_image

  # During the sale: the old total (the item's old price plus each pick's old surcharge), nil when there is nothing to strike through.
  def on_sale? = @form.on_sale?

  def was_coins = (@form.was_floor_total if on_sale?)

  def was_hours_text = (Prize.hours_text_for(was_coins) if on_sale?)

  private

  # What is stored is checked when it is saved (User), but a goal is read on every dashboard: anything that is not a flat map of keys reads as
  # no picks, and "" ("no choice") is left out.
  def usable(picks)
    Shop::Options.parse(picks).reject { |_, option| option.empty? }
  rescue Shop::OptionsMalformed
    {}
  end
end
