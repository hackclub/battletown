module ShopHelper
  VERIFY_URL = "https://auth.hackclub.com".freeze

  # "1 coin", "30 coins", "1,200 coins".
  def coins_text(amount) = "#{number_with_delimiter(amount)} #{amount == 1 ? 'coin' : 'coins'}"

  # A price: "Free" for zero.
  def price_text(amount) = amount.zero? ? "Free" : coins_text(amount)

  # "December 31" (Eastern): a date of the sale as the pages say it.
  def sale_date_text(time, format = "%B %-d") = time.in_time_zone("America/New_York").strftime(format)

  # "2 days": how long the sale lasts after the last review (config/shop_sale.yml).
  def sale_grace_text = pluralize(ShopItems::Sale.grace_days, "day")

  # A sale's old price, put just before the price it was cut to: the old price struck through, after the pink "Sale" pill unless `pill: false`
  # (the Armoury, whose banner already says there is a sale). A strikethrough is not read out, so the old price is also said in words: "Sale,
  # was 400 coins, now" (or "was 400 coins, now") then the price. `struck` is what is shown struck through ("400", "4 hours"), `unit` what a
  # screen reader also hears after it when the struck text has no unit of its own ("coins"). `struck_data` marks the struck text for a script
  # that keeps it current (the item page's old total, option_picker_controller.js).
  def sale_was(struck, unit: nil, pill: true, struck_data: nil)
    safe_join([ (tag.span("Sale", class: "badge sale-tag", data: { variant: "primary" }) if pill), (" " if pill), tag.span("#{', ' if pill}was ", class: "visually-hidden"),
                tag.s(struck, class: "sale-was", data: struck_data), tag.span("#{" #{unit}" if unit}, now ", class: "visually-hidden"), " " ].compact)
  end

  # Orders carry a calendar date in the person's own zone (UTC when unset).
  def order_date(time, user = current_user)
    zone = ActiveSupport::TimeZone[user.time_zone.to_s] || ActiveSupport::TimeZone["UTC"]
    time.in_time_zone(zone).strftime("%-d %b %Y")
  end

  # A group with more choices than this is a dropdown instead of radios, so the form stays short on a phone.
  OPTION_RADIOS_UP_TO = 6

  # Choices (colour, size: plans/shop-options.md, 8). The page's numbers come from the one Shop::Options::Form, so what it shows and what it
  # sends are the same; the Stimulus controller (option_picker_controller.js) only re-adds the same integers when a radio changes.

  # What the group costs at least when nothing is chosen in it: the cheapest choice of a required group, nothing for an optional one.
  def option_group_floor(group) = group.min_delta

  # Does any choice shown add coins? Then the price on the item page reads "from X coins" until every group has a pick.
  def option_price_varies?(form) = form.groups.any? { |group| group.options.any? { |option| option.coins_delta.positive? } }

  # The lowest the item can cost with what is chosen now (a group nobody has picked in yet counts at its cheapest).
  def option_price_floor(form) = form.floor_total

  def option_price_from?(form) = option_price_varies?(form) && form.groups.any? { |group| group.selected_key.blank? }

  # The price before any group's pick is added: the base plus what the order keeps in groups that are no longer offered. The controller adds
  # the checked inputs' `data-delta` to this one number.
  def option_picker_base(form) = form.total - form.groups.sum { |group| group.options.find(&:selected?)&.coins_delta.to_i }

  # The data attributes that turn a page section into one option picker. `current` is what an order holds now (0 on the item page), `balance` the
  # coins the person can use, `label` the button's words before the amount ("Place order for"; none: the button text is left alone).
  # On an item, `art:` ("image", or "cutout" in a pop-up) lets the picker swap the picture to the picked choice's, `meter: true` lets it move the
  # pop-up's progress bar and hours, and `saved:` (option_picks_signature of the goal's picks) lets it say "Update goal" once the picks differ.
  # During the sale the old total's starting point comes along too, so the struck price follows the picks.
  def option_picker_data(form, balance:, current: 0, label: nil, art: nil, meter: false, saved: nil)
    { controller: "option-picker", option_picker_base_value: option_picker_base(form), option_picker_current_value: current,
      option_picker_balance_value: balance, option_picker_label_value: label.to_s, option_picker_varies_value: option_price_varies?(form),
      option_picker_was_base_value: (option_picker_was_base(form) if form.sale?), option_picker_art_value: art,
      option_picker_coins_per_hour_value: (Game::Config.current.coins_per_hour if meter), option_picker_saved_value: saved }.compact
  end

  # The old price before any pick's old surcharge is added (the sale's counterpart of option_picker_base).
  def option_picker_was_base(form) = form.was_base

  # Picks as one string, the same one option_picker_controller.js builds from what is checked: "options[amount]=usd_50&options[colour]=white".
  def option_picks_signature(picks) = picks.map { |group, option| "options[#{group}]=#{option}" }.sort.join("&")

  # Does the Armoury pop-up show this item's choices? Only when they change what you see: a choice that costs more, or one with its own picture.
  def option_choices_in_popup?(prize)
    prize.active_option_groups.any? { |group| group.options.any? { |option| option.coins_delta.positive? || option.image? } }
  end

  def verification_label(user) = user.verification_status.tr("_", " ")

  # The eligibility gate's two extra states (flag `eligibility_gate`): the same words wherever they show. The reason a
  # person is not eligible is never given, here or anywhere.
  def eligibility_text(state)
    case state
    when :not_eligible then "#{Shop::NotEligible::TEXT} #{Eligibility::Config.current.help_line}"
    when :stale then Shop::NeedsRecheck::TEXT
    end
  end

  # Staff pages: "verified", plus (flag on) whether Hack Club Auth said they are YSWS eligible and whether the copy is old.
  def staff_identity_text(user)
    text = verification_label(user)
    return text unless Features.enabled?(:eligibility_gate, user)

    text += ", YSWS eligible: #{user.ysws_eligible? ? 'yes' : 'no'}"
    text += ", needs re-check" if user.verification_verified? && user.verification_stale?
    text
  end

  # Names that read wrongly in a sentence ("can't be sent to Britain (UK)"): the rest come from TZInfo as they are.
  COUNTRY_NAMES = { "GB" => "the UK", "US" => "the US", "NL" => "the Netherlands", "AE" => "the United Arab Emirates", "KR" => "South Korea",
                    "CZ" => "Czechia", "PH" => "the Philippines" }.freeze

  # "the UK" for "GB", "India" for "IN": a country's English name as it reads after "sent to", or the code itself when it is not a country.
  def country_name(code)
    COUNTRY_NAMES.fetch(code.to_s) { TZInfo::Country.get(code.to_s).name }
  rescue TZInfo::InvalidCountryCode
    code.to_s
  end
end
