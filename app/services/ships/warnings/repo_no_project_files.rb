module Ships
  module Warnings
    # The repository has to hold the project: files a reviewer can read. Warns when, at the newest commit when the ship was sent, it
    #   - has nothing but notes, pictures or an archive (a README, a journal, a zip), kind "no_source" (or "archive_only" when a zip/rar/7z is there instead of the files), or
    #   - is a Godot project with scenes or scripts but no project.godot, kind "godot_project_missing".
    # Files under addons/, vendor/, node_modules/, .github/ and docs/ are not the player's source and do not count. A tree GitHub cut short is not judged.
    class RepoNoProjectFiles
      SOURCE = %w[py js mjs cjs ts tsx jsx html htm css scss vue svelte rb php java kt kts swift m mm c h cc cpp hpp cs go rs lua gd tscn tres gdshader unity prefab shader glsl
                  sh bat ps1 dart scala zig nim ex exs erl hs clj ml fs r jl sql asm s pde ino sb3 json yml yaml toml xml gradle rpy gml yy].freeze
      # What a repository with no project in it holds: notes, pictures, sound, documents.
      NOT_PROJECT = %w[md markdown txt rst png jpg jpeg gif svg webp ico bmp mp3 wav ogg mp4 mov webm pdf docx license gitignore gitattributes].freeze
      ARCHIVE = %w[zip rar 7z tar gz tgz].freeze
      IGNORED_DIRS = %w[addons vendor node_modules .github docs doc .git].freeze

      def self.call(context) = new(context).result

      def initialize(context)
        @context = context
      end

      def result
        tree = @context.source.tree
        return Warnings.unchecked("repo_no_project_files", "files could not be listed") if tree.nil?
        return Warnings.unchecked("repo_no_project_files", "file list was cut short") if tree[:truncated]

        own = tree[:paths].reject { |path| path.split("/").any? { |part| IGNORED_DIRS.include?(part.downcase) } }
        ext = ->(path) { File.extname(path).delete(".").downcase }
        project = own.reject { |path| NOT_PROJECT.include?(ext.(path)) || ARCHIVE.include?(ext.(path)) || File.basename(path).start_with?(".") || File.basename(path).match?(/\A(license|readme|journal|changelog)/i) }
        archives = own.select { |path| ARCHIVE.include?(ext.(path)) }
        godot_parts = own.count { |path| %w[tscn gd tres].include?(ext.(path)) }
        facts = { files: tree[:paths].size, project_files: project.size, archives: archives.size }

        if project.empty?
          Warnings.warn("repo_no_project_files", facts.merge(kind: archives.any? ? "archive_only" : "no_source"))
        elsif godot_parts.positive? && own.none? { |path| path.end_with?("project.godot") }
          Warnings.warn("repo_no_project_files", facts.merge(kind: "godot_project_missing"))
        else
          Warnings.ok("repo_no_project_files", facts)
        end
      end
    end
  end
end
