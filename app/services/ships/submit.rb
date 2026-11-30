module Ships
  # Creates (or updates) a project's ship and, when asked, submits it. Everything happens under the owner's and the
  # project's row locks, so two quick clicks, two tabs or two projects cannot open two ships or double-count a window.
  #
  # The hours window is read again under the lock and written onto the ship (`coded_seconds`, the dates, the
  # seconds per date, the Hackatime project names it covers): that snapshot is what staff review and what pays out,
  # and the names keep those hours covered wherever the links move later. Hours coded afterwards go to the next
  # ship. Raises a Ships::Submit::Refused subclass when the project cannot be shipped right now; otherwise returns the
  # ship (saved, or unsaved with errors when the form was not valid).
  #
  #   Ships::Submit.call(project: project, attributes: { description:, repo_url:, demo_url: }, submit: true)
  #   Ships::Submit.call(project: project, ship: draft, attributes: {...}, submit: true)   # continue a draft
  #
  # The ship page is also where a project's details are edited, so `project_attributes` (name, kind, idea, GitHub link, demo link, tutorial answer and link) and
  # `hackatime_names` / `add_names` (see Projects::SaveDetails) can ride along. They are saved in the same transaction, after the locks and
  # BEFORE the hours window is read (a link added on this page counts in this very save), and the ship's own GitHub and demo links are then
  # stamped from the project (one editable field; the ship column is a snapshot). The rules:
  # - details invalid: nothing at all is saved (the project carries the errors, the returned ship is unsaved);
  # - details valid but the ship cannot be written (refused, or the ship form is not complete): the details and link changes ARE saved,
  #   then the refusal is raised (or the unsaved ship returned) so the page can say what is still missing;
  # - everything valid: project, links and ship commit together.
  #
  # The tutorial guard (projects/battletown/DECISIONS.md): sending a ship for review needs an answer to "is this based on a tutorial, guide, jam or
  # template?", and a "yes" needs the player's own words about what they changed (ships.made_it_own). The answer lives on the project too
  # (`based_on_tutorial`, `tutorial_url`, saved with the other details) so the player is not asked twice; each ship keeps a snapshot. A draft may
  # leave it open. Nothing here can tell whether a project really is a tutorial: staff read the answer and reject a tutorial followed as written.
  #
  # Emits `ship_submitted.battletown` (ship_id only) after the ship is saved as submitted, and then checks whether the hours
  # just shipped brought down the weekly boss (Bosses::CheckDefeat.for_ship: shipping is what damages the boss). Last of all it pushes the new
  # state of the boss stage to every open dashboard (Bosses::Live), once the transaction is behind it.
  class Submit
    class Refused < StandardError; end
    class NoHackatimeLink < Refused; end
    class NoHours < Refused; end
    class TooFewHours < Refused; end
    class AlreadyOpen < Refused
      attr_reader :ship

      def initialize(ship)
        @ship = ship
        super("this project already has an open ship")
      end
    end
    class NotEditable < Refused; end

    def self.call(**args) = new(**args).call

    # `after_save` (optional) is called with the ship inside the same transaction once it has been saved (the screenshots
    # of the flagged `ship_screenshots` feature use it, so the ship and its images are saved together or not at all).
    def initialize(project:, attributes:, submit:, ship: nil, config: Config.current, now: Time.current, after_save: nil,
                   project_attributes: nil, hackatime_names: nil, add_names: [], shown_names: nil)
      @after_save = after_save
      @project_attributes = project_attributes
      @hackatime_names = hackatime_names
      @add_names = add_names
      @shown_names = shown_names
      @project = project
      @attributes = attributes
      @submit = submit
      @ship = ship
      @config = config
      @now = now
    end

    def call
      saved = false
      refusal = nil
      Ship.transaction do
        # The owner's row first: coverage is per Hackatime project across all their projects, so two of their
        # projects must not read the same uncovered hours at once (a link can move between them meanwhile).
        User.lock.find(@project.user_id)
        @project.lock!
        # Details first: a ship built on the project (prepare_ship) would be validated with it, half filled in.
        details = save_details
        ship, refusal = attempt { prepare_ship }
        if details && !details.ok?
          @ship = ship || @project.ships.build(user: @project.user)
          @ship.assign_attributes(@attributes)
          collect_ship_errors(@ship) unless refusal
          next # nothing was written: the project holds the errors
        end
        window, refusal = attempt { Window.call(@project).tap { |found| check_window!(found) } } unless refusal
        next if refusal # the details (if any) are kept; the ship is not written

        apply(ship, window)
        saved = ship.save
        @after_save&.call(ship) if saved
        @ship = ship
      end
      raise refusal if refusal
      if saved && @submit
        instrument
        defeated = Bosses::CheckDefeat.for_ship(@ship)
        # After the transaction has committed, and it never fails the ship: Bosses::Live logs and swallows whatever goes wrong.
        Bosses::Live.ship_submitted(@ship, defeated: defeated)
      end
      @ship
    rescue ActiveRecord::RecordNotUnique
      raise AlreadyOpen, @project.ships.open_now.first
    end

    private

    # Runs the block; a Refused is handed back instead of raised, so the details saved before it are not rolled back.
    def attempt
      [ yield, nil ]
    rescue Refused => error
      [ nil, error ]
    end

    def prepare_ship
      open = @project.ships.open_now.first
      if @ship
        raise NotEditable, "only a draft can be changed" unless open == @ship && open.status_draft?

        open
      else
        raise AlreadyOpen, open if open

        @project.ships.build(user: @project.user)
      end
    end

    def check_window!(window)
      raise NoHackatimeLink, "link a Hackatime project first" unless @project.hackatime_links.exists?
      raise NoHours, "no coded time since the last ship" if window.empty?
      raise TooFewHours, "not enough coded time yet" if @submit && window.seconds < @config.min_seconds
    end

    # The project's details and links, when the caller sent them; nil otherwise.
    def save_details
      return unless @project_attributes || @hackatime_names || @add_names.present?

      Projects::SaveDetails.call(project: @project, user: @project.user, attributes: @project_attributes || {},
                                 hackatime_names: @hackatime_names, add_names: @add_names, shown_names: @shown_names)
    end

    # Nothing is saved when the project's details are wrong, but the ship form's own problems (no description yet) are shown with them.
    def collect_ship_errors(ship)
      window = Window.call(@project)
      return if window.empty?

      apply(ship, window)
      ship.valid?
    end

    def apply(ship, window)
      ship.assign_attributes(@attributes)
      ship.assign_attributes(repo_url: @project.repo_url, demo_url: @project.demo_url) if @project_attributes
      stamp_tutorial(ship)
      ship.declaration_required = @submit # sending it for review needs the tutorial question answered; a draft may leave it open
      ship.assign_attributes(coded_seconds: window.seconds, window_start_date: window.start_date, window_end_date: window.end_date,
                             daily_seconds: window.seconds_by_date.transform_keys(&:iso8601), hackatime_projects: window.hackatime_projects)
      return ship.status = "draft" unless @submit

      ship.status = "submitted"
      ship.submitted_at = @now
    end

    # The tutorial guard: the ship keeps its own copy of the answer, like the links. An answer sent with this save (the project's, just
    # saved) is copied onto the ship; with none sent, a ship that has no answer yet takes the project's earlier one (nil when never asked).
    def stamp_tutorial(ship)
      return unless @project_attributes&.key?(:based_on_tutorial) || ship.tutorial_based.nil?

      ship.tutorial_based = @project.based_on_tutorial
      ship.tutorial_url = @project.tutorial_url
    end

    def instrument
      ActiveSupport::Notifications.instrument("ship_submitted.battletown", ship_id: @ship.id)
    end
  end
end
