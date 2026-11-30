module Projects
  # Adds a project from the "Add a project" modal (and its plain page): a name and, usually, the Hackatime projects it counts time
  # from. Everything else (kind, idea, GitHub link, demo link) is filled in later, on the project's edit page or at ship; it is still
  # accepted here when sent, so an older client keeps working.
  #
  #   result = Projects::Create.call(user: user, attributes: { name: "Space Farm" }, hackatime_names: %w[space-farm], require_link: true)
  #   result.ok?       # => true when the project (and every link) is saved
  #   result.project   # => saved, or unsaved with its errors (a link problem comes as a base error)
  #
  # All or nothing: a bad name or a bad link saves neither. The owner's row is locked, so two quick submits cannot slip past the
  # project limit. `require_link` makes at least one Hackatime project a must (the modal sets it only when it offered a list to pick from).
  class Create
    Result = Data.define(:ok, :project) do
      def ok? = ok
    end

    def self.call(**args) = new(**args).call

    def initialize(user:, attributes:, hackatime_names: [], require_link: false)
      @user = user
      @attributes = { kind: "undecided" }.merge(attributes.to_h.symbolize_keys)
      @names = Array(hackatime_names).map { |name| name.to_s.strip }.reject(&:empty?).uniq
      @require_link = require_link
    end

    def call
      @user.with_lock do
        project = @user.projects.build(@attributes)
        valid = project.valid?
        project.errors.add(:base, "Pick a Hackatime project, or choose \"I'll link one later\".") if @require_link && @names.empty?
        project.errors.add(:base, "A project can link up to #{HackatimeLink::MAX_PER_PROJECT} Hackatime projects") if @names.size > HackatimeLink::MAX_PER_PROJECT
        links = @names.map { |name| HackatimeLink.new(project: project, user: @user, hackatime_project: name, link_method: "manual") }
        bad = links.find { |link| !link.valid? }
        project.errors.add(:base, LinkHackatime.error_message(bad, bad.hackatime_project, @user)) if bad
        next Result.new(ok: false, project: project) unless valid && project.errors.empty?

        Project.transaction do
          project.save!
          links.each(&:save!)
        end
        Result.new(ok: true, project: project)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      project = @user.projects.build(@attributes)
      project.errors.add(:base, "Couldn't add that project. Please try again.")
      Result.new(ok: false, project: project)
    end
  end
end
