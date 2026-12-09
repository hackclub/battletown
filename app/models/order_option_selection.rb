# What an order chose in one option group, as the ORDER's own copy (plans/shop-options.md, 2.4). The group and option labels, their
# keys, the group's position and the option's price delta are copied here when the choice is made, so renaming, re-pricing or archiving
# an option later never changes an order, and nothing here is a text appended to `orders.prize_name`.
#
# One row per (order, group, revision). Revision 0 is what was chosen when ordering; revision n is written by the n-th change after
# ordering (Orders::ChangeOptions). The CURRENT picks of an order are the rows whose `superseded_at_revision` is NULL: a change writes
# new rows only for groups whose option changed, stamps the rows they replace, and leaves unchanged groups alone (so an unchanged pick
# keeps its original delta). Clearing a group stamps its row and writes none. A partial unique index allows one current row per group
# per order, so two options of one group can never both count.
#
# Rows are append-only: a saved row is read-only and never deleted by the app (the database removes them with the order, and so with the
# person). The one permitted change is the "superseded" stamp, through `supersede!`. The foreign keys into the catalogue are RESTRICT,
# so an option or group that an order used can never be deleted. No column holds anything about a person.
class OrderOptionSelection < ApplicationRecord
  belongs_to :order, inverse_of: :option_selections
  belongs_to :shop_option_group
  belongs_to :shop_option, -> { without_content }

  validates :group_key, :option_key, format: { with: ShopOptionText::KEY_FORMAT }
  validates :group_label, :option_label, presence: true, length: { maximum: ShopOptionText::LABEL_MAX }
  validate :labels_have_no_control_characters
  validates :group_position, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: ShopOptionText::POSITION_MAX }
  validates :coins_delta, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :superseded_at_revision, numericality: { only_integer: true }, allow_nil: true
  validate :superseded_after_it_was_made
  validate :option_belongs_to_group

  # The picks an order holds now.
  scope :current, -> { where(superseded_at_revision: nil) }
  scope :in_display_order, -> { order(:group_position, :id) }

  # A new (unsaved) revision-`revision` row for `option`, with the labels, keys and delta copied from the live catalogue. `coins_delta:` keeps a
  # delta that was agreed earlier (a pick the buyer already holds is not re-priced).
  def self.snapshot_of(option, order:, revision: 0, coins_delta: nil)
    group = option.group
    new(order: order, shop_option_group: group, shop_option: option, group_key: group.key, group_label: group.label, group_position: group.position,
        option_key: option.key, option_label: option.label, coins_delta: coins_delta || option.coins_delta, revision: revision)
  end

  # Stamps rows as replaced by `revision` (the only update a row ever gets). Only rows still current are touched, so doing it twice is
  # harmless. Returns how many it stamped.
  def self.supersede!(ids, revision)
    where(id: ids, superseded_at_revision: nil).update_all(superseded_at_revision: revision)
  end

  def current? = superseded_at_revision.nil?

  # Append-only, like OrderEvent: `update`, `save` on a saved row and `destroy` are refused (`update_all` in `supersede!` is the
  # deliberate way round, and the database cascade on the order is the only delete).
  def readonly? = !new_record? || super

  def delete = raise(ActiveRecord::ReadOnlyRecord, "order option selections are append-only")

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "order option selections are append-only" }

  private

  def labels_have_no_control_characters
    errors.add(:base, "Labels can't have control characters") if [ group_label, option_label ].any? { |label| label.to_s.match?(ShopOptionText::CONTROL) }
  end

  def superseded_after_it_was_made
    return if superseded_at_revision.nil? || revision.nil?

    errors.add(:superseded_at_revision, "must come after the revision that made it") unless superseded_at_revision > revision
  end

  # The database holds the same fact as a composite foreign key; this says it before an insert.
  def option_belongs_to_group
    return if shop_option.nil? || shop_option_group_id.nil?

    errors.add(:shop_option, "is not in that group") unless shop_option.shop_option_group_id == shop_option_group_id
  end
end
