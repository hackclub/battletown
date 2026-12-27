# The Save Point icon pack (MingCute, Apache 2.0), vendored as SVG files in app/assets/icons/mingcute and drawn inline so they take the text colour.
#   icon("search", size: 18)
module IconHelper
  ICON_DIR = Rails.root.join("app/assets/icons/mingcute").freeze

  def icon(name, size: 18, **options)
    markup = IconHelper.svgs.fetch(name.to_s) { raise ArgumentError, "No icon named #{name.inspect}" }
    classes = [ "icon", "icon--#{name}", options[:class] ].compact.join(" ")
    markup.sub(/ width="24" height="24"/, %( viewBox="0 0 24 24" class="#{classes}" width="#{size}" height="#{size}" aria-hidden="true" focusable="false")).html_safe
  end

  def self.svgs
    @svgs = nil if Rails.env.development?
    @svgs ||= ICON_DIR.glob("*.svg").to_h { |file| [ file.basename(".svg").to_s, file.read.strip ] }
  end
end
