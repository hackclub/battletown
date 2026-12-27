module Ships
  module Warnings
    # A playable link must lead to something a person can run or play. This only ever judges links on github.com (an itch.io page, a download page, a hosted site, GitHub
    # Pages, Vercel, Netlify or the player's own website are never flagged: a link on another host is always :ok). On github.com it warns when the link is
    #   - a page of the code (the repository, a folder, a file): kind "code_page" (links that open the code in an editor, Codespaces or github.dev, are "code_editor"),
    #   - a release that does not exist (or no releases at all): kind "release_missing",
    #   - a release whose only assets are source or a script (or that has none): kind "release_no_build".
    # A release counts as a build when any asset is an executable, installer, package, app bundle or an archive that is not named as source.
    class PlayableNotBuild
      BUILD_EXT = %w[exe msi dmg pkg app appimage deb rpm apk aab ipa jar war whl gem nupkg vsix crx xpi love wasm swf nes gb gba rom bin run x86_64 flatpak snap].freeze
      ARCHIVE_EXT = %w[zip 7z rar tar gz tgz xz bz2].freeze
      # An unnamed-extension file (a Linux binary) must be this big to count: a script is a few KB.
      BINARY_MIN_BYTES = 100_000
      # Pages that open the CODE in an editor, not the project running.
      EDITOR_HOSTS = %w[codespaces.new github.dev vscode.dev gitpod.io].freeze
      SOURCE_NAME = /(?:\A|[^a-z])(?:src|source|sources)(?:[^a-z]|\z)/i

      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        link = @context.demo_url.to_s.strip
        return Warnings.unchecked("playable_not_build", "no playable link yet") if link.empty?

        uri = URI.parse(link)
        return Warnings.warn("playable_not_build", kind: "code_editor") if uri.is_a?(URI::HTTPS) && EDITOR_HOSTS.include?(uri.host.to_s.downcase)
        return Warnings.ok("playable_not_build", host: "other") unless uri.is_a?(URI::HTTPS) && %w[github.com www.github.com].include?(uri.host.to_s.downcase)

        owner, repo, area, kind, *rest = uri.path.to_s.split("/").reject(&:empty?)
        return Warnings.warn("playable_not_build", kind: "code_page") if repo.nil? || area != "releases"

        source = same_repo?(owner, repo) ? @context.source : @context.repo_for.call(owner, repo)
        release = case kind
        when "tag" then source.release_by_tag(rest.join("/"))
        when "latest" then source.latest_release
        when "download" then { assets: [ { name: rest.last.to_s, size: BINARY_MIN_BYTES } ] }
        when nil then source.releases&.then { |list| list.empty? ? :none : { assets: list.flat_map { |entry| entry[:assets] } } }
        else :none
        end
        return Warnings.unchecked("playable_not_build", "release could not be read") if release.nil?
        return Warnings.warn("playable_not_build", kind: "release_missing") if release == :none

        assets = release[:assets]
        builds = assets.select { |asset| build?(asset) }
        facts = { assets: assets.size, build_assets: builds.size, asset_names: assets.map { |asset| asset[:name] }.first(8) }
        builds.any? ? Warnings.ok("playable_not_build", facts) : Warnings.warn("playable_not_build", facts.merge(kind: "release_no_build"))
      rescue URI::InvalidURIError
        Warnings.unchecked("playable_not_build", "link did not parse")
      end

      def same_repo?(owner, repo)
        source = @context.source
        source.respond_to?(:owner) && "#{owner}/#{repo}".casecmp?("#{source.owner}/#{source.name}")
      end

      def build?(asset)
        extension = File.extname(asset[:name]).delete(".").downcase
        return true if BUILD_EXT.include?(extension)
        return !asset[:name].match?(SOURCE_NAME) if ARCHIVE_EXT.include?(extension)

        extension.empty? && asset[:size].to_i >= BINARY_MIN_BYTES
      end
    end
  end
end
