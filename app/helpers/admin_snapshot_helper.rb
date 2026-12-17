# Small icons for the Snapshot tab. The app's content security policy lets pages load pictures only from this site, so a repo host's own favicon can't be
# shown (and the server never fetches one: that would let a player's link make the server call out). The common code hosts get their mark drawn inline,
# any other host gets a generic branch mark, and the host name is always the tooltip and the screen reader label.
module AdminSnapshotHelper
  REPO_ICONS = {
    "github.com" => "M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0016 8c0-4.42-3.58-8-8-8z",
    "gitlab.com" => "M8 15.2 11 6H5zM8 15.2 5 6H1.2zM1.2 6 .1 9.4c-.1.3 0 .6.3.8L8 15.2zM1.2 6h3.8L3.4.9c-.1-.3-.5-.3-.6 0zM8 15.2 11 6h3.8zM14.8 6l1.1 3.4c.1.3 0 .6-.3.8L8 15.2zM14.8 6H11L12.6.9c.1-.3.5-.3.6 0z",
    "codeberg.org" => "M8 1 .5 14h15zM8 5.5 11.8 12H4.2z",
    "bitbucket.org" => "M.8 1.5c-.4 0-.7.4-.6.8l2.2 12.9c.1.3.4.6.7.6h10.4c.3 0 .5-.2.6-.5L16 2.3c.1-.4-.2-.8-.6-.8zM9.7 10.6H6.4L5.5 5.7h5z"
  }.freeze
  GENERIC_REPO_ICON = "M4 1.8a2 2 0 011 3.8v4.8a2 2 0 11-1.6 0V5.6A2 2 0 014 1.8zm8 1.4a2 2 0 011.2 3.6c-.2 2-1.7 3-3.7 3.2v-1.6c1.3-.1 2-.5 2.1-1.6A2 2 0 0112 3.2z"

  # The small Telescreen link beside the Hackatime hours: the player's workbench with this ship's projects.
  # With `label` the whole text is the link (the review check); without, only the icon is.
  def telescreen_link(user, projects, label: nil)
    link_to Telescreen.hackatime_url(user, projects), target: "_blank", rel: "noopener", class: (label ? "snapshot-telescreen" : "btn"), data: (label ? nil : { variant: "icon-link" }), title: "Open in Telescreen", "aria-label": "Open in Telescreen" do
      icon("search", size: (label ? 16 : 22))
    end
  end

  def repo_host(url)
    URI.parse(url.to_s).host.to_s.downcase.delete_prefix("www.")
  rescue URI::InvalidURIError
    ""
  end

  # `editable` (the live ship): the icon is always there, even with no link yet, and a right click on it opens an inline field to change the link.
  def repo_icon_link(url, editable: false)
    return unless url.to_s.start_with?("https://") || editable

    host = repo_host(url)
    path = REPO_ICONS.fetch(host, GENERIC_REPO_ICON)
    svg = host == "github.com" ? icon("github", size: 22) : tag.svg(tag.path(d: path), viewBox: "0 0 16 16", width: 22, height: 22, fill: "currentColor", "aria-hidden": "true")
    icon_link(svg, url, "Code on #{host.presence || 'the web'}", editable ? "repo_url" : nil)
  end

  def demo_icon_link(url, editable: false)
    return unless url.to_s.start_with?("https://") || editable

    svg = icon("play", size: 22)
    icon_link(svg, url, "Open the demo", editable ? "demo_url" : nil)
  end

  private

  # A link icon; with `field` it can be edited by a right click (inline-edit#editLink). Without a link yet it is a plain button that does the same on click.
  def icon_link(svg, url, label, field)
    data = field ? { action: "contextmenu->inline-edit#editLink", field: field, url: url.to_s } : {}
    if url.to_s.start_with?("https://")
      link_to svg, url.to_s, class: "btn", title: field ? "#{label} (right click to change)" : label, "aria-label": label, rel: "noopener noreferrer", target: "_blank", data: data.merge(variant: "icon-link")
    else
      tag.button(svg, type: "button", class: "btn", title: "#{label}: none yet, right click to add", "aria-label": "#{label}: none yet", data: data.merge(variant: "icon-link empty", action: "contextmenu->inline-edit#editLink click->inline-edit#editLink"))
    end
  end

  # [[hackatime project, seconds]] for the projects a ship counted, inside its window ("3h" each in the compact label). A linked project with no time shows 0.
  def hackatime_hours(ship) = Ships::ReviewContext.hackatime_hours(ship)

  # "pixel-forge · 3h" (hours to one decimal at most, no trailing zero).
  def hackatime_hours_label(name, seconds)
    "#{name} · #{number_with_precision(seconds / 3600.0, precision: 1, strip_insignificant_zeros: true)}h"
  end

  # The three figures Fraudy gives a project, in the pill: [icon] number, no space. Drawn (hidden) by the server with the app's own icons; the review page fills
  # the numbers and unhides them once the project is scored (review_checklist_controller). Slot, then icon: human = person, AI = robot, what Fraudy would count = warning.
  FRAUD_FIGURES = [ [ "human", "person" ], [ "ai", "robot" ], [ "total", "warning" ] ].freeze

  # A Hackatime project's pill on the review page ("pixel-forge · 3h"). With Fraudy's check on it is a link in waiting (no href until Fraudy has scored it) that
  # holds the hidden figure slots and a hidden "checking" mark, together in one group that wraps as a whole; with the check off it is the plain pill it always was.
  def hackatime_chip(name, seconds, fraud: false)
    label = hackatime_hours_label(name, seconds)
    return tag.span(label, class: "badge chip-name", data: { variant: "name" }) unless fraud

    figures = FRAUD_FIGURES.map { |slot, icon_name| fraud_slot(slot, icon_name) } + [ fraud_slot("checking", "clock") ]
    tag.a(safe_join([ label, " ", tag.span(tag.span("", class: "fraud-div", aria: { hidden: true }) + safe_join(figures, " "), class: "fraud-figs") ]), class: "badge chip-name", data: { variant: "name", fraud_project: name })
  end

  def fraud_slot(slot, icon_name)
    tag.span(safe_join([ icon(icon_name, size: 14), tag.span("", data: { fraud_figure: "" }) ]), class: "fraud-fig", hidden: true, data: { fraud_slot: slot })
  end

  # The key under the pills, shown by the review page with Fraudy's answers: the same three icons the pills carry.
  def fraud_key
    tag.p(safe_join([ tag.span(icon("person", size: 14) + "human", class: "fraud-fig"), " ", tag.span(icon("robot", size: 14) + "AI", class: "fraud-fig"), " ",
                      tag.span(icon("warning", size: 14) + "Fraudy would count", class: "fraud-fig"),
                      ". The color of a pill is Fraudy's fraud level. Unusual is not proof: you still decide." ]), class: "field__hint", hidden: true, data: { fraud_key: "" })
  end
end
