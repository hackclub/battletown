# A shop order: a request for one item, paid for in coins. Created only through Shop::Purchase / Shop::ClaimSticker and
# changed only through the Orders services (Hold, Release, Ship, Fulfil, Cancel, Refund, AddNote, UpdateTracking; they hold
# the user lock, write the order_events history and keep the coin ledger in step). A physical order has at most one shipping
# address (OrderAddress, chosen from Hack Club Auth at checkout, encrypted, kept with the order whatever its status and deleted only with the
# order or the person, through account deletion: projects/battletown/specs/contract.md, "Shipping addresses"); it is never read here except
# to say whether there is one. `coins` is the price at order time: the TOTAL held, that is the
# item's own price (`base_coins`) plus the deltas of the options the buyer chose.
#
# Options (colour, size: plans/shop-options.md): what the order chose lives in OrderOptionSelection rows, the order's own snapshot of the
# group and option labels, keys and price deltas, composed here on read. `prize_name` is never touched. An order placed before options
# existed has no rows, no `base_coins` and revision 0; every reader below treats that as "no options" and it keeps working everywhere.
# `options_revision` counts the changes made after ordering (Orders::ChangeOptions). Invariant kept by the two services that write it
# (Shop::Purchase and Orders::ChangeOptions), not by a validation (it would break mid-transaction updates):
# coins == base_price + the deltas of the current rows.
#
# Statuses: requested (waiting for the team), on_hold (parked by staff; the buyer still sees "Requested"), shipped, fulfilled,
# cancelled (before it was sent) and refunded (after it was sent). The allowed moves live in Orders::StateMachine.
class Order < ApplicationRecord
  KINDS = %w[purchase signup_sticker event_sticker].freeze
  # The kinds that are posted as a letter (a sticker fits an envelope), so the team sends them to Theseus in one batch instead of packing them
  # (Orders::TheseusBatch). Today that is the free signup sticker and an event's limited sticker; a purchase is packed by hand.
  LETTER_MAIL_KINDS = %w[signup_sticker event_sticker].freeze
  STATUSES = %w[requested on_hold shipped fulfilled cancelled refunded].freeze
  # Not finished: the team still has something to do (or is waiting for the parcel to arrive).
  OPEN_STATUSES = %w[requested on_hold shipped].freeze
  KEY_MAX = 100
  TRACKING_NUMBER_FORMAT = /\A[A-Za-z0-9][A-Za-z0-9 -]{2,59}\z/
  TRACKING_LABEL_MAX = 40

  has_many :events, class_name: "OrderEvent", dependent: nil
  # Kept with the order whatever its status; deleted by the database (ON DELETE CASCADE) only when the order or the person goes.
  has_one :address, class_name: "OrderAddress", dependent: nil, inverse_of: :order
  has_many :option_selections, class_name: "OrderOptionSelection", dependent: nil, inverse_of: :order
  has_many :current_option_selections, -> { current.in_display_order }, class_name: "OrderOptionSelection", dependent: nil, inverse_of: :order
  belongs_to :user

  # One current pick as the order remembers it: the labels and delta are the snapshot, whatever the catalogue says now.
  OptionLine = Data.define(:group_key, :group_label, :option_key, :option_label, :coins_delta)

  validates :prize_key, inclusion: { in: ->(_) { Prize.keys } }
  validates :prize_name, presence: true, length: { maximum: 100 }
  validates :coins, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :base_coins, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :options_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :kind, inclusion: { in: KINDS }
  validates :status, inclusion: { in: STATUSES }
  validates :idempotency_key, presence: true, length: { maximum: KEY_MAX }
  validate :price_matches_kind
  validate :base_is_within_total
  validate :tracking_is_well_formed, if: :tracking_changed?

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }
  scope :unfinished, -> { where(status: OPEN_STATUSES) }
  # Letter mail the team has not sent yet and can send now: requested (not on hold, not finished) and with a shipping address on file.
  scope :letter_mail, -> { where(kind: LETTER_MAIL_KINDS) }
  scope :letter_mail_ready, -> { letter_mail.where(status: "requested").where("EXISTS (SELECT 1 FROM order_addresses WHERE order_addresses.order_id = orders.id)") }
  # What the team has to act on first: requested, then on hold, then shipped, then the finished ones; newest first inside each.
  scope :queue_order, lambda {
    order(Arel.sql("CASE status WHEN 'requested' THEN 0 WHEN 'on_hold' THEN 1 WHEN 'shipped' THEN 2 ELSE 3 END"), created_at: :desc, id: :desc)
  }

  # The columns the buyer's list (orders/index, the "Your orders" pop-up) shows, and nothing else: no tracking number, no idempotency key.
  BUYER_LIST_COLUMNS = %w[id user_id prize_key prize_name coins kind status created_at shipped_at fulfilled_at cancelled_at refunded_at].freeze
  # The buyer's list: those columns, plus whether the order has a shipping address as a plain true or false (an EXISTS in the same query), so
  # listing orders never loads an address row, encrypted or not. Read it with #address_on_file?.
  scope :for_buyer_list, lambda {
    select(*BUYER_LIST_COLUMNS.map { |name| arel_table[name] },
           Arel.sql("EXISTS (SELECT 1 FROM order_addresses WHERE order_addresses.order_id = orders.id) AS address_on_file"))
  }

  STATUSES.each do |name|
    define_method(:"#{name}?") { status == name }
  end

  def signup_sticker? = kind == "signup_sticker"

  def event_sticker? = kind == "event_sticker"

  # A sticker the person claimed for nothing (the signup one or an event's): no choices to change, and the buyer does not cancel it.
  def free_claim? = signup_sticker? || event_sticker?

  def letter_mail? = LETTER_MAIL_KINDS.include?(kind)

  # Whether a shipping address was chosen: from the list's EXISTS when the order came from `for_buyer_list`, else from the association.
  def address_on_file? = has_attribute?(:address_on_file) ? self[:address_on_file] : address.present?

  def prize = Prize.find(prize_key)

  # The name as it was when ordered, so a retired catalogue item still reads properly.
  def display_name = prize_name.presence || prize&.name || "Item"

  def emoji = prize&.emoji

  # What the buyer is shown: a hold is staff-only, so it reads exactly like a request.
  def buyer_status = on_hold? ? "requested" : status

  def unfinished? = OPEN_STATUSES.include?(status)

  # Is the item posted to the buyer? An unknown (retired) item counts as physical: the safe side for a parcel.
  def requires_shipping? = prize.nil? || prize.requires_shipping?

  # Physical, still on its way to being sent, and no address on file: the staff queue chips it and Orders::Ship refuses it.
  # Orders placed before addresses existed show it too, and are shipped with an explicit staff override.
  def address_needed? = (requested? || on_hold?) && requires_shipping? && !address

  # The buyer may swap the address while the team has not sent the order.
  def address_changeable? = (requested? || on_hold?) && requires_shipping?

  def tracking? = tracking_number.present?

  # What the order chose now, in the group order the buyer saw, from the snapshot rows: [] for an order without options (every order
  # placed before the feature). Reads what the order has preloaded (`includes(:current_option_selections)`), else asks the database
  # afresh each time, so a change made through the services is seen straight away.
  def option_lines
    selections = association(:current_option_selections).loaded? ? current_option_selections.to_a : association(:current_option_selections).scope.to_a
    selections.map do |row|
      OptionLine.new(group_key: row.group_key, group_label: row.group_label, option_key: row.option_key, option_label: row.option_label, coins_delta: row.coins_delta)
    end
  end

  def options? = option_lines.any?

  # "Black / M": the choices only, for a queue line or a title. nil when there are none.
  def options_text(separator: " / ") = option_lines.map(&:option_label).join(separator).presence

  # "Colour: Black; Size: M": with the group names, for the order page and the CSV. nil when there are none.
  def options_labeled = option_lines.map { |line| "#{line.group_label}: #{line.option_label}" }.join("; ").presence

  # The item's own price when the order was made (an order from before options has no `base_coins`: then `coins` is it).
  def base_price = base_coins || coins

  # What the choices added to the item's price.
  def options_total = coins - base_price

  # Which options were chosen when ordering (revision 0, superseded or not) as sorted [group key, option key] pairs: what a replay of the
  # same idempotency key is compared with, so changing the choices later does not turn a retry into a conflict.
  def original_signature
    rows = association(:option_selections).loaded? ? option_selections.select { |row| row.revision.zero? } : option_selections.where(revision: 0).to_a
    rows.map { |row| [ row.group_key, row.option_key ] }.sort
  end

  # The same pairs for what the order holds now.
  def current_signature = option_lines.map { |line| [ line.group_key, line.option_key ] }.sort

  # Can this actor still change the choices? The rule is one pure function, Orders::StateMachine.options_changeable?(status, actor); the
  # free sticker has no choices to change.
  def options_changeable_by?(actor)
    return false if free_claim?

    Orders::StateMachine.options_changeable?(status, actor)
  end

  # Whole days since the order was placed (never negative).
  def age_days(now = Time.current) = [ ((now - created_at) / 1.day).floor, 0 ].max

  # Waiting for the team for `overdue_days` or more (only `requested`; a hold, a sent order or a finished one is not overdue).
  def overdue?(now = Time.current) = requested? && age_days(now) >= Orders::Config.current.overdue_days

  private

  def price_matches_kind
    return if coins.nil?

    errors.add(:coins, "must be 0 for a sticker claim") if free_claim? && coins.positive?
    errors.add(:coins, "must be more than 0 for a purchase") if kind == "purchase" && coins.zero?
  end

  def base_is_within_total
    return if base_coins.nil? || coins.nil?

    errors.add(:base_coins, "can't be more than the coins the order holds") if base_coins > coins
  end

  def tracking_changed? = tracking_carrier_changed? || tracking_number_changed? || tracking_label_changed?

  def tracking_is_well_formed
    if tracking_number.blank? && tracking_carrier.blank?
      errors.add(:tracking_label, "needs a carrier") if tracking_label.present?
      return
    end

    errors.add(:tracking_carrier, "must be one of the listed carriers") unless Orders::Config.current.carrier(tracking_carrier)
    errors.add(:tracking_number, "is needed with a carrier") if tracking_number.blank?
    errors.add(:tracking_number, "can only use letters, numbers, spaces and hyphens (3 to 60 characters)") if tracking_number.present? && !tracking_number.match?(TRACKING_NUMBER_FORMAT)
    errors.add(:tracking_label, "is only for the carrier \"Other\"") if tracking_label.present? && tracking_carrier != "other"
    errors.add(:tracking_label, "is too long (at most #{TRACKING_LABEL_MAX} characters)") if tracking_label.to_s.length > TRACKING_LABEL_MAX
    errors.add(:tracking_label, "can't have control characters") if tracking_label.to_s.match?(/[[:cntrl:]]/)
    errors.add(:base, "Tracking can only be added once the order is shipped") unless shipped_at
  end
end
