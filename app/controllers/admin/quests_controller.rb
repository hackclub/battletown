module Admin
  # The daily quests. Not behind the `quests` flag: staff write them before they go live to players (a 404 for non-admins, like every admin route). Staff WRITE every quest by hand: a title, a
  # description, an optional picture and the day it goes live; nothing is generated. The index is the schedule: each upcoming day with its
  # quests, and a day that lacks an easy, a medium or a hard quest marked as needing one. A quest is added one at a time (new) or a week at once (bulk), and
  # can be edited or deleted until its day has gone live (the Quest model refuses it afterwards whatever the form says).
  class QuestsController < BaseController
    before_action :set_quest, only: %i[edit update destroy]

    DAYS_AHEAD = 14
    MAX_DAYS_AHEAD = 56
    PAST_DAYS = 3

    def index
      @today = Quest.latest_zone_today
      @days_ahead = params[:days].to_i.clamp(1, MAX_DAYS_AHEAD) if params[:days].present?
      @days_ahead ||= DAYS_AHEAD
      @tiers = Quests::Config.current.tiers
      @range = (@today - PAST_DAYS)..(@today + @days_ahead - 1)
      @schedule = Quest.schedule(@range)
      @needing = (@today..@range.end).count { |date| missing_tiers(@schedule.fetch(date, [])).any? }
    end

    def new
      tiers = Quests::Config.current.tiers
      @quest = Quest.new(starts_on: params[:day].present? ? safe_date(params[:day]) : first_open_day,
                         difficulty: tiers.include?(params[:difficulty]) ? params[:difficulty] : Quests::Config.current.default_difficulty)
    end

    def create
      @quest = Quest.new(quest_params)
      problem = apply_picture
      if problem.nil? && saved_and_audited("quest_created") { @quest.save }
        redirect_to admin_quests_path, notice: "Saved the quest for #{@quest.starts_on.strftime('%A %-d %B')}.", status: :see_other
      else
        @quest.errors.add(:image, problem) if problem
        render :new, status: :unprocessable_content
      end
    end

    def edit
      redirect_to(admin_quests_path, alert: "That quest has already gone live, so it can't be changed.", status: :see_other) if @quest.started?
    end

    def update
      return redirect_to(admin_quests_path, alert: "That quest has already gone live, so it can't be changed.", status: :see_other) if @quest.started?

      @quest.assign_attributes(quest_params)
      problem = apply_picture
      if problem.nil? && saved_and_audited("quest_updated") { @quest.save }
        redirect_to admin_quests_path, notice: "Saved the quest for #{@quest.starts_on.strftime('%A %-d %B')}.", status: :see_other
      else
        @quest.errors.add(:image, problem) if problem
        render :edit, status: :unprocessable_content
      end
    end

    # A quest that has not gone live has nobody attached to it, so deleting it loses nothing.
    def destroy
      if @quest.legacy? || @quest.started?
        return redirect_to(admin_quests_path, alert: "That quest has already gone live, so it can't be deleted.", status: :see_other)
      end

      ActiveRecord::Base.transaction do
        AdminAudit.record!(actor: current_user, action: "quest_deleted", subject: @quest, metadata: { quest_id: @quest.id, starts_on: @quest.starts_on.iso8601 })
        @quest.destroy!
      end
      redirect_to admin_quests_path, notice: "Deleted the quest.", status: :see_other
    end

    def new_bulk
      @start = safe_date(params[:day]) || first_open_day
      @rows = {}
    end

    # A week of quests at once: a start day and, for each of the 7 days, up to one title and description pair per difficulty. Rows with no title and
    # no description are skipped. All or nothing: if any row is not valid, nothing is saved and the form comes back with what was typed.
    def create_bulk
      @start = safe_date(bulk_params[:starts_on]) || first_open_day
      @rows = bulk_params[:rows].to_h
      @built = built_quests
      if @built.empty?
        flash.now[:alert] = "Nothing to save: write at least one title and description."
        return render(:new_bulk, status: :unprocessable_content)
      end

      ActiveRecord::Base.transaction do
        @built.each(&:save!)
        AdminAudit.record!(actor: current_user, action: "quests_bulk_created", subject: @built.first, metadata: { quest_ids: @built.map(&:id).join(","), quests_made: @built.size, first_day: @start.iso8601 })
      end
      redirect_to admin_quests_path, notice: "Saved #{helpers.pluralize(@built.size, 'quest')} from #{@start.strftime('%A %-d %B')}.", status: :see_other
    rescue ActiveRecord::RecordInvalid => error
      @bulk_error = "#{error.record.starts_on&.strftime('%a %-d %b')}: #{error.record.errors.full_messages.to_sentence}"
      render :new_bulk, status: :unprocessable_content
    end

    private

    def set_quest = @quest = Quest.daily.find(params[:id])

    def quest_params = params.expect(quest: %i[starts_on title description difficulty]).to_h

    def bulk_params = params.fetch(:bulk, {}).permit(:starts_on, rows: {})

    def tiers = Quests::Config.current.tiers

    # The difficulties a day has no quest of yet (staff aim for one of each).
    def missing_tiers(quests) = tiers - quests.map(&:difficulty)

    def built_quests
      @rows.flat_map do |day, slots|
        date = @start + day.to_i
        next [] unless slots.respond_to?(:values) && day.to_s.match?(/\A[0-6]\z/)

        slots.filter_map do |slot, row|
          slot_index = slot.to_i
          next unless row.respond_to?(:key?) && slot_index.between?(0, tiers.size - 1)

          title = row["title"].to_s.strip
          description = row["description"].to_s.strip
          Quest.new(starts_on: date, title: title, description: description, difficulty: tiers.fetch(slot_index)) unless title.empty? && description.empty?
        end
      end
    end

    # The first day with fewer than the wanted number of quests, from today on (where a new quest is most useful).
    def first_open_day
      today = Quest.latest_zone_today
      counts = Quest.daily.where(starts_on: today..(today + 60)).group(:starts_on).distinct.count(:difficulty)
      (today..(today + 60)).find { |date| counts.fetch(date, 0) < tiers.size } || today
    end

    def safe_date(text) = (Date.iso8601(text.to_s) rescue nil)

    # The save and its audit row in one transaction (nothing is written when the quest is refused).
    def saved_and_audited(action)
      ActiveRecord::Base.transaction do
        yield.tap { |ok| AdminAudit.record!(actor: current_user, action: action, subject: @quest, metadata: { quest_id: @quest.id, starts_on: @quest.starts_on.iso8601, difficulty: @quest.difficulty }) if ok }
      end
    end

    # The picture field: a new upload replaces the picture, "Remove the picture" clears it. Returns the reason in words when the upload cannot be
    # used (nothing is saved then), nil otherwise.
    def apply_picture
      fields = params[:quest]
      return unless fields.respond_to?(:key?)

      upload = fields[:image]
      if upload.present?
        return "That wasn't a file we could read." unless upload.respond_to?(:tempfile)

        @quest.attach_image(ShipImages::Processor.call(upload, config: ShopItems::Config.current))
      elsif fields[:remove_image] == "1"
        @quest.remove_image
      end
      nil
    rescue ShipImages::Rejected => error
      error.message
    end
  end
end
