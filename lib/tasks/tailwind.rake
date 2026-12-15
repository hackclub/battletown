# tailwindcss-rails builds app/assets/tailwind/application.css into app/assets/builds/tailwind.css. Here its build and watch
# tasks are replaced so the output goes to vendor/assets/builds/ instead, and two more entries are built too (showcase.css for /dev/basecoat, onboarding_legacy.css for the onboarding frame). Everything under app/assets/**/*.css that sits in app/assets/stylesheets is linked on EVERY page by
# `stylesheet_link_tag :app` (and test/integration/stylesheets_test.rb counts those links), so the Tailwind build is linked by
# name instead, first in the application layout's head (see app/views/layouts/application.html.erb and docs/basecoat-port.md).
# assets:precompile and test:prepare still run the build: the gem hooks them to the task name, which stays.
namespace :tailwindcss do
  # entry file => output file. The site build is linked on every page; the showcase build only by layouts/basecoat (/dev/basecoat).
  BASECOAT_TAILWIND_BUILDS = {
    "app/assets/tailwind/application.css" => "vendor/assets/builds/tailwind.css",
    "app/assets/tailwind/showcase.css" => "vendor/assets/builds/showcase.css",
    "app/assets/tailwind/onboarding_legacy.css" => "vendor/assets/builds/onboarding_legacy.css"
  }.freeze

  def self.basecoat_commands(debug:, silent:)
    root = Rails.root
    BASECOAT_TAILWIND_BUILDS.map do |input, output|
      command = [ Tailwindcss::Ruby.executable, "-i", root.join(input).to_s, "-o", root.join(output).to_s ]
      command << "--minify" unless debug || Rails.application.config.assets.css_compressor.present?
      command << "--silent" if silent
      command
    end
  end

  Rake::Task["tailwindcss:build"].clear if Rake::Task.task_defined?("tailwindcss:build")
  Rake::Task["tailwindcss:watch"].clear if Rake::Task.task_defined?("tailwindcss:watch")
  Rake::Task["tailwindcss:clobber"].clear if Rake::Task.task_defined?("tailwindcss:clobber")

  desc "Build Tailwind + Basecoat (site build and /dev/basecoat showcase) into vendor/assets/builds/"
  task build: :environment do |_, args|
    basecoat_commands(debug: args.extras.include?("debug"), silent: args.extras.include?("silent")).each do |command|
      system(*command, exception: true)
    end
  end

  desc "Watch and rebuild the Tailwind + Basecoat site build on file changes"
  task watch: :environment do |_, args|
    command = basecoat_commands(debug: args.extras.include?("debug"), silent: args.extras.include?("silent")).first + [ "-w" ]
    Tailwindcss::ProcessRunner.spawn_and_wait({}, *command)
  end

  desc "Remove the Tailwind + Basecoat builds (vendor/assets/builds/*.css)"
  task :clobber do
    rm_rf Dir["vendor/assets/builds/[^.]*.css"], verbose: false
  end
end
