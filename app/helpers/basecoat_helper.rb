# Which Basecoat component kinds are switched on. app/assets/tailwind/application.css is the one list: a kind is on when it has an
# uncommented `@import "./kinds/<kind>.css"` line there. The layout publishes it as <meta name="basecoat-kinds"> for
# app/javascript/basecoat_loader.js, which leaves every other kind's script detached from the site's own markup.
module BasecoatHelper
  SITE_ENTRY = "app/assets/tailwind/application.css".freeze
  KINDS_DIR = "app/assets/tailwind/kinds".freeze

  def self.kinds_on(root = Rails.root)
    root.join(SITE_ENTRY).read.gsub(%r{/\*.*?\*/}m, "").scan(%r{^@import "\./kinds/([a-z-]+)\.css";}).flatten
  end

  # Read once in production; read on every call in development, so editing the entry file shows at once.
  def self.kinds_on_cached
    return kinds_on if Rails.env.development?

    @kinds_on_cached ||= kinds_on
  end

  def self.kinds_all(root = Rails.root)
    Dir[root.join(KINDS_DIR, "*.css")].map { |path| File.basename(path, ".css") }.sort
  end

  def basecoat_kinds_meta(all: false)
    kinds = all ? BasecoatHelper.kinds_all : BasecoatHelper.kinds_on_cached
    tag.meta(name: "basecoat-kinds", content: kinds.join(" "))
  end
end
