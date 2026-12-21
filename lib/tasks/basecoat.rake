# Basecoat ships its style pack (vendor/basecoat/styles/vega.css) as ONE file for every component. The site switches a component
# kind on at a time (docs/basecoat-port.md), so the pack is cut at its own `/* Name */` comments into one file per section under
# app/assets/tailwind/vega/. The vendored file is never edited; the slices are generated and checked in, and a test fails when they
# no longer match it (test/integration/basecoat_test.rb). Run `bin/rails basecoat:split` after upgrading Basecoat.
require Rails.root.join("lib/basecoat_vega").to_s

namespace :basecoat do
  desc "Cut vendor/basecoat/styles/vega.css into one file per component under app/assets/tailwind/vega/"
  task :split do
    dir = Rails.root.join(BasecoatVega::SLICES)
    FileUtils.mkdir_p(dir)
    slices = BasecoatVega.slices(Rails.root)
    Dir[dir.join("*.css")].each { |f| File.delete(f) unless slices.key?(File.basename(f, ".css")) }
    slices.each { |name, text| File.write(dir.join("#{name}.css"), text) }
    puts "#{slices.size} slices in #{BasecoatVega::SLICES}"
  end
end
