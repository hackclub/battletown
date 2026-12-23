# Staff-only UI: green for development-only controls, orange for admin-only ones (like Hack Club Bank).
# Always wrap staff UI in one of these helpers so it cannot reach ordinary users; the gating is server-side.
# See projects/battletown/specs/contract.md ("Staff-only UI") and app/assets/stylesheets/staff.css.
module StaffHelper
  # Renders the block only when Rails.env is development.
  #   <%= dev_tool(:div) { button_to "Dev login", dev_login_path } %>
  # `label: false` drops the "Dev" tag when the content already says so (e.g. the Dev login button).
  def dev_tool(tag = :div, label: true, **options, &block)
    return unless Rails.env.development?

    staff_tool("dev", "Dev", tag, label, options, &block)
  end

  # Renders the block only for a signed-in admin (User#admin?, currently always false).
  def admin_tool(tag = :div, label: true, **options, &block)
    return unless signed_in? && current_user.admin?

    staff_tool("admin", "Admin", tag, label, options, &block)
  end

  private

  def staff_tool(kind, name, tag, label, options, &block)
    options[:class] = class_names("#{kind}-only", ("#{kind}-only--unlabelled" unless label), options[:class])
    content_tag(tag, options) do
      # Real text for screen readers; the visible CSS tag has empty content alt text so it is not read twice.
      safe_join([ (content_tag(:span, "#{name} only: ", class: "visually-hidden") if label), capture(&block) ].compact)
    end
  end

  # What an order is expected to cost Hack Club (Orders::CostSnapshot): "$84.99 (UK)", "$83.81 (ROW, estimated from the blended cost)", or
  # why there is none. Staff pages only: a buyer never sees a cost.
  def order_cost_text(order)
    return "Not known (the item had no costs when it was ordered)" if order.cost_cents.nil?

    where = [ order.cost_region || "no address", ("estimated from the blended cost" if order.cost_estimated) ].compact.join(", ")
    "#{number_to_currency(order.cost_cents / 100.0)} (#{where})"
  end

  # What Hack Club actually paid (Orders::RecordPaid), and how far it was from the expected cost: "$88.40 ($3.41 more than expected)".
  def order_paid_text(order)
    paid = number_to_currency(order.paid_cents / 100.0)
    return paid if order.cost_cents.nil?

    gap = order.paid_cents - order.cost_cents
    return "#{paid} (as expected)" if gap.zero?

    "#{paid} (#{number_to_currency(gap.abs / 100.0)} #{gap.positive? ? 'more' : 'less'} than expected)"
  end
end
