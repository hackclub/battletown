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
  # A ship that is sent for review is put on the boss that is live at that moment and given the damage multiplier it deals (Bosses::Assign.attach),
  # and in the same transaction, under the boss chain lock, the boss is checked for defeat (Bosses::Assign.settle: shipping is what damages the
  # boss, and a boss that falls gets its successor at once). The chain lock comes last in the lock order (user, project, ship, chain). When the
  # lock is not free in time the whole submit is rolled back and Busy is raised: nothing is half saved.
  #
  # Once the transaction has committed it emits `ship_submitted.battletown` (ship_id only), tells analytics about a defeat and a spawn, and last of
  # all pushes the new state of the boss stage to every open dashboard (Bosses::Live).
  class Submit
    class Refused < StandardError; end
    class NoHackatimeLink < Refused; end
    class NoHours < Refused; end
    class AlreadyOpen < Refused
      attr_reader :ship

      def initialize(ship)
        @ship = ship
        super("this project already has a draft ship")
      end
    end
    class NotEditable < Refused; end
    # A reviewer rejected this project's last ship (Ships::Reject): it cannot be shipped again, not even as a draft.
    class ProjectRejected < Refused
      def initialize(message = "this project was rejected, so it can't be shipped again") = super
    end
    # The program is over and this project has no ship sent back for changes (Ships::Deadline). A draft is fine, sending is not.
    class ShippingClosed < Refused
      def initialize(message = Deadline.message) = super
    end
    # A staff member has simulated time on their own account (StaffSimulation): sending a ship for review would put it on the live boss,
    # which everybody shares, so it is refused until the simulated time is reset. A draft is fine (the ship page shows the hours). Someone who
    # is no longer staff is never refused: StaffSimulation.blocks? takes their leftover simulated rows out first (a system removal).
    class SimulatedTime < Refused
      def initialize(message = "You have simulated staff time on your account, and a ship sent with it would hurt the live boss " \
                               "for everyone. Reset the simulated time first (gear menu, Staff: add time), then ship your real time.") = super
    end
    # The boss chain lock was not free in time (a defeat is being recorded): nothing was saved, try again in a moment.
    class Busy < Refused
      def initialize(message = "busy, try again in a moment") = super
    end

    def self.call(**args) = new(**args).call

    # `after_save` (optional) is called with the ship inside the same transaction once it has been saved (the screenshots
    # of the flagged `ship_screenshots` feature use it, so the ship and its images are saved together or not at all).
    def initialize(project:, attributes:, submit:, ship: nil, config: Config.current, now: Time.current, after_save: nil,
                   project_attributes: nil, hackatime_names: nil, add_names: [], shown_names: nil, enforce_deadline: true)
      @enforce_deadline = enforce_deadline # false only for the dev simulator's made-up ships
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
      outcome = nil
      Ship.transaction do
        # The owner's row first: coverage is per Hackatime project across all their projects, so two of their
        # projects must not read the same uncovered hours at once (a link can move between them meanwhile).
        User.lock.find(@project.user_id)
        @project.lock!
        # Before the window is read: a former staff member's leftover simulated rows go now, a staff member with simulated time is refused below.
        @simulated = StaffSimulation.blocks?(@project.user, trigger: "ship_submit")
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
        Bosses::Assign.attach(ship) if @submit
        saved = @submit ? ship.save(context: :submission) : ship.save
        @after_save&.call(ship) if saved
        outcome = Bosses::Assign.settle(ship) if saved && @submit
        # A "stuck" survey ask is over once the player has shipped (fails safe: Nps::Asks reports and swallows its own errors).
        Nps::Asks.moot_stuck_safely(@project.user, now: @now) if saved && @submit
        @ship = ship
      end
      raise refusal if refusal
      if saved && @submit
        instrument
        announce(outcome)
        # After the transaction has committed, and it never fails the ship: Bosses::Live logs and swallows whatever goes wrong.
        Bosses::Live.ship_submitted(@ship, defeated: outcome.defeated?)
        queue_double_claim_check
        # Fraudy's check starts now, so it is usually ready when a reviewer opens the ship. It only writes cache entries and enqueues, never raises, and does
        # nothing with the flag off.
        Ships::FraudCheck.request(@ship)
      end
      @ship
    rescue ActiveRecord::RecordNotUnique
      open = @project.ships.open_now.order(:id).to_a
      raise AlreadyOpen, (open.find(&:status_draft?) || open.first)
    rescue Bosses::Chain::Busy
      raise Busy
    end

    private

    # Another program may have counted this time already (flag `double_claim_floor`). A queue failure never errors a saved ship: the review page runs the same
    # check when a reviewer opens it.
    def queue_double_claim_check
      ShipsDoubleClaimFloorJob.perform_later(@ship.id) if HackatimeNameFloor.enabled?
    rescue StandardError => error
      Rails.logger.error("double_claim_floor job not queued ship=#{@ship.id} error=#{error.class}")
    end

    # Runs the block; a Refused is handed back instead of raised, so the details saved before it are not rolled back.
    def attempt
      [ yield, nil ]
    rescue Refused => error
      [ nil, error ]
    end

    # A project holds one draft, and any number of waiting ships: a waiting ship does not stop the next one (the player can ship again
    # before the first is reviewed; the new window only holds hours no ship has taken). Checked under the project lock taken above.
    def prepare_ship
      open = @project.ships.open_now.order(:id).to_a
      if @ship
        raise NotEditable, "only a draft can be changed" unless @ship.status_draft? && open.include?(@ship)

        @ship
      else
        raise AlreadyOpen, open.find(&:status_draft?) if open.any?(&:status_draft?)

        @project.ships.build(user: @project.user)
      end
    end

    def check_window!(window)
      raise ProjectRejected if @project.rejected_ship
      raise ShippingClosed if @submit && @enforce_deadline && Deadline.closed_for?(@project, now: @now)
      raise NoHackatimeLink, "link a Hackatime project first" unless @project.hackatime_links.exists?
      raise NoHours, "no coded time since the last ship" if window.empty?
      raise SimulatedTime if @submit && @simulated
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
      ship.errors.delete(:boss) # the boss is stamped only when the ship is really written (Bosses::Assign), not while the form is checked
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
      ship.boss_hit_seconds = boss_hit_seconds(window)
    end

    def boss_hit_seconds(window) = BossHit.seconds(user_id: @project.user_id, project_id: @project.id, names: window.hackatime_projects, seconds_by_date: window.seconds_by_date)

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

    # What the boss chain did with this ship, told to analytics once the transaction is behind it: the ship that brought a boss down is credited
    # with the defeat and with the successor that took over (the analytics events need a person, and the boss row is the record of every spawn).
    def announce(outcome)
      return unless outcome.defeated?

      Analytics::Product.boss_defeated(outcome.boss, @ship)
      Analytics::Product.boss_spawned(outcome.successor, @ship) if outcome.successor
    end
  end
end
