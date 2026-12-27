module Projects
  # The one save path for a project's details, shared by the project edit page and the ship page: the fields a person can change
  # (name, kind, idea, GitHub link, demo link, and the tutorial answer the ship page asks: based_on_tutorial, tutorial_url) and which Hackatime projects belong to it, all or nothing.
  #
  #   result = Projects::SaveDetails.call(project: project, user: user, attributes: { name: "Space Farm" },
  #                                       hackatime_names: %w[space-farm], add_names: %w[typed-name])
  #   result.ok?        # => true when the fields and the links are saved
  #   result.project    # => the project; on a failure its errors say why (the links' problems come as base errors)
  #   result.added      # => the names newly linked; result.removed => the names unlinked
  #
  # `hackatime_names` is the list the person ticked: names linked now that the form SHOWED (`shown_names`) but are not in it are unlinked
  # (and remembered as declined, so automatic linking leaves them alone), names in it that are not linked yet are linked. A link the form
  # never showed (made in another tab after the page loaded) is left alone. `shown_names` nil means the list was complete (every name
  # linked now was on offer). `hackatime_names` nil means the form had no such list (an old tab, a script), and then no link is ever
  # removed. `add_names` only ever adds (the typed field).
  # Nothing is written when anything is invalid. Safe to call inside a transaction: it uses a savepoint.
  class SaveDetails
    ALLOWED = %i[name kind idea repo_url demo_url based_on_tutorial tutorial_url].freeze
    Result = Data.define(:ok, :project, :added, :removed) do
      def ok? = ok
    end

    def self.call(**args) = new(**args).call

    def initialize(project:, user:, attributes: {}, hackatime_names: nil, add_names: [], shown_names: nil)
      @project = project
      @user = user
      @attributes = attributes.to_h.symbolize_keys.slice(*ALLOWED)
      @listed = hackatime_names.nil? ? nil : clean(hackatime_names)
      @typed = clean(add_names)
      @shown = shown_names.nil? ? nil : clean(shown_names)
    end

    def call
      @project.assign_attributes(@attributes)
      return failure unless @project.valid?

      current = @project.hackatime_links.order(:id).to_a
      current_names = current.map(&:hackatime_project)
      wanted = (@listed || current_names) | @typed
      removed = @listed ? (@shown ? current_names & @shown : current_names) - wanted : []
      added = wanted - current_names

      Project.transaction(requires_new: true) do
        @project.save!
        current.select { |link| removed.include?(link.hackatime_project) }.each do |link|
          link.destroy!
          LinkSuggestions.remember_decline!(@project, link.hackatime_project)
        end
        added.each { |name| @project.hackatime_links.create!(user: @user, hackatime_project: name, link_method: "manual") }
        # A pending question about a name just chosen by hand is answered by choosing it.
        @project.link_suggestions.pending.where(hackatime_project: added).update_all(state: "accepted", updated_at: Time.current) if added.any?
      end
      Result.new(ok: true, project: @project, added: added, removed: removed)
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      @project.errors.clear
      @project.errors.add(:base, link_message(e))
      failure
    end

    private

    def failure = Result.new(ok: false, project: @project, added: [], removed: [])

    def clean(names) = Array(names).map { |name| name.to_s.strip }.reject(&:empty?).uniq

    def link_message(error)
      return "Couldn't save that. Please try again." unless error.respond_to?(:record) && error.record.is_a?(HackatimeLink)

      LinkHackatime.error_message(error.record, error.record.hackatime_project, @user)
    end
  end
end
