# A shop item's option group as the catalogue facade hands it out (Prize#option_groups): a frozen value, for RENDERING only. Anything that
# decides money or validity (what a choice costs, whether it is still offered) reads fresh rows inside its transaction instead
# (Shop::Options::Resolver). `options` holds PrizeOption values in staff order, archived ones included.
PrizeOptionGroup = Data.define(:id, :key, :label, :required, :active, :position, :options) do
  def required? = required == true

  def active? = active == true

  def active_options = options.select(&:active?).freeze

  # Shown to a player: active, and with at least one active option.
  def offered? = active? && options.any?(&:active?)
end
