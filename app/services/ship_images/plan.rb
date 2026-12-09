module ShipImages
  # What a ship form post asks to do with a ship's screenshots (flag `ship_screenshots`), worked out and checked BEFORE
  # the ship is saved, so a bad file never leaves a half-saved ship: build it, show `errors` if there are any, otherwise
  # `commit!` it inside the transaction that saves the ship (Ships::Submit's `after_save`).
  #
  # The form has one slot per position (1 to max_files). Params: `images[<position>][file]` (an upload),
  # and `images[<position>][remove]` ("1" to remove it). There is no description field any more (2026-12-06): an `alt` param an old form
  # still sends is ignored, and a description already stored with a screenshot stays (also on "fix and ship again").
  #   - a file in a slot replaces what is there (a new slot is filled);
  #   - remove empties the slot;
  #   - a new ship made from a rejected one ("fix and ship again", `carry_from`) keeps that ship's screenshots in the
  #     slots the teen does not change or remove, copied (the bytes are already re-encoded).
  # Files are processed one at a time (ShipImages::Processor); only the small WebP results are held until commit.
  #
  # Where the bytes go (flag `r2_storage`): `stage!` runs BEFORE the ship's transaction, because putting an object to R2 is a network call and
  # that transaction holds the user, project and boss-chain locks. It puts every new picture and every picture carried from a rejected ship (a
  # copy always gets its OWN object, so deleting one ship's picture never breaks the other's) and remembers where each went; `commit!` then
  # only writes rows. If the save does not use the objects (a validation, a busy chain, a rollback) `finish!` enqueues them for deletion.
  # A picture replaced or removed goes through ImageStore.delete_rows, which writes its object's key to the deletion outbox in the same
  # transaction, so a failed submit keeps the old object.
  # Screenshots can be changed while the ship is a draft (or being made); once it is submitted or decided they are read-only.
  class Plan
    EDITABLE_STATUSES = %w[draft changes_needed].freeze
    Slot = Data.define(:position, :upload, :alt, :remove)
    Replacement = Data.define(:position, :processed, :alt)
    # A picture ready to be saved: the processed WebP, where `stage!` put it (an ImageStore::Slot::Staged: nil stored means Postgres), and when the
    # player agreed that it may go to Hack Club (nil when it was uploaded, or first uploaded, under the old copy).
    Prepared = Data.define(:position, :processed, :alt, :staged, :consent_at)

    attr_reader :errors

    # `hack_club_consent`: the form showed the copy that says the first screenshot goes to Hack Club with an approved ship (the Unified YSWS push is
    # on), so new uploads are stamped `hack_club_consent_at`. `additions_only`: a ship already submitted may only get pictures in its EMPTY slots
    # (nothing replaced, removed or relabelled), so a player can add the screenshot the push needs while their ship waits for review.
    def self.build(params:, ship: nil, carry_from: nil, config: Config.current, hack_club_consent: false, additions_only: false, staff_edit: false)
      new(params: params, ship: ship, carry_from: carry_from, config: config, hack_club_consent: hack_club_consent, additions_only: additions_only, staff_edit: staff_edit).tap(&:build)
    end

    def initialize(params:, ship:, carry_from:, config:, hack_club_consent: false, additions_only: false, staff_edit: false)
      @staff_edit = staff_edit
      @params = indifferent(params)
      @ship = ship
      @carry_from = carry_from
      @config = config
      @hack_club_consent = hack_club_consent
      @additions_only = additions_only
      @errors = []
      @replacements = []
      @removals = []
      @alt_changes = {}
      @carried = []
      @prepared = nil
    end

    def build
      slots = parse_slots
      return if slots.empty? && @carry_from.nil?

      touched = slots.select { |slot| slot.upload || slot.remove || slot.alt }
      if @additions_only || @staff_edit
        return unless additions_allowed?(touched)
      elsif touched.any? && !editable?
        @errors << "Screenshots can't be changed once a ship has been submitted."
        return
      end

      slots.each { |slot| plan_slot(slot) }
      plan_carried(slots)
      check_duplicates
    ensure
      @errors.uniq!
    end

    def errors? = @errors.any?

    # True when the plan adds or replaces a picture with a new upload.
    def adds? = @replacements.any?

    # True when committing would change anything.
    def changes? = [ @replacements, @removals, @alt_changes, @carried ].any?(&:present?)

    # How many screenshots the ship will have once this plan is committed (the ones it has, less the removed, plus the new and the carried).
    def count_after
      positions = existing.keys - @removals
      (positions + @replacements.map(&:position) + @carried.map(&:first)).uniq.size
    end

    # Of those, how many the player agreed may go to Hack Club: kept pictures that were, new ones when this form said so, carried ones that were.
    def consented_count_after
      replaced = @replacements.map(&:position)
      kept = existing.reject { |position, image| @removals.include?(position) || replaced.include?(position) || image.hack_club_consent_at.nil? }.keys
      carried = @carried.map(&:first).select { |position| carried_images[position]&.hack_club_consent_at }
      (kept + (@hack_club_consent ? replaced : []) + carried).uniq.size
    end

    # Puts the new and carried pictures where they belong (R2 with the flag on, otherwise nothing: they go in the row). Call it after `build`
    # and BEFORE the ship is saved, outside any transaction. If a picture cannot be put (R2 down, slow, refused, switched on but not set up) it
    # releases the objects already put, adds one friendly message to `errors` and saves nothing; the caller shows `errors` as it does for a bad
    # file. `actor` is whoever is saving (the flag can be on for staff only, and staff see the error code too).
    def stage!(actor: nil)
      return if @prepared
      return @prepared = [] unless changes?

      slot = ImageStore::Slots::SHIP
      prepared = []
      begin
        @replacements.each do |change|
          prepared << Prepared.new(position: change.position, processed: change.processed, alt: change.alt, staged: slot.stage(change.processed, actor: actor),
                                   consent_at: (Time.current if @hack_club_consent))
        end
        @carried.each do |position, alt|
          processed = carried_picture(position)
          # A copy keeps the consent of the picture it was copied from: carrying it into a new ship is not a new upload.
          prepared << Prepared.new(position: position, processed: processed, alt: alt, staged: slot.stage(processed, actor: actor),
                                   consent_at: carried_images[position]&.hack_club_consent_at) if processed
        end
      rescue ImageStore::Error => error
        ImageStore::Staging.release(prepared.filter_map { |picture| picture.staged.stored&.key })
        @errors << ImageStore::Friendly.message(error, actor: actor, what: "screenshots")
        return
      end
      @prepared = prepared
    end

    # After the save, whichever way it went: enqueues the objects `stage!` put that no row ended up using. Never raises. Call it in an `ensure`.
    def finish!
      ImageStore::Staging.finish!(staged_keys)
    end

    # Applies the plan to the saved `ship`. Call it inside the transaction that saved the ship (after `stage!`: nothing here touches the network).
    def commit!(ship)
      return unless changes?

      ensure_staged!
      ImageStore.delete_rows(ShipImage.where(ship_id: ship.id, position: @removals + @prepared.map(&:position)))
      ShipImage.fix_staff_order!(ship) if @staff_edit
      @prepared.each { |picture| store(ship, picture) }
      @alt_changes.each { |position, alt| ShipImage.where(ship_id: ship.id, position: position).update_all(alt: alt) }
    end

    private

    def indifferent(params)
      hash = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params
      hash.is_a?(Hash) ? hash.with_indifferent_access : {}
    end

    # `staff_edit`: a reviewer fixing a ship that waits for review (Admin::ShipImagesController); any slot may be added, replaced or removed.
    def editable? = @ship.nil? || EDITABLE_STATUSES.include?(@ship.status) || (@staff_edit && @ship.status_submitted?)

    # A submitted ship: only new pictures, only in empty slots.
    def additions_allowed?(touched)
      if @ship.nil? || !@ship.status_submitted?
        @errors << "Screenshots can only be added to a ship that is waiting for review."
      elsif touched.any? { |slot| slot.remove || existing.key?(slot.position) || slot.upload.nil? }
        @errors << "A ship waiting for review can only get new screenshots in its empty slots."
      end
      @errors.empty?
    end

    def existing = @existing ||= (@ship&.persisted? ? ShipImage.without_content.where(ship_id: @ship.id).index_by(&:position) : {})

    def carried_images = @carried_images ||= (@carry_from ? @carry_from.images.index_by(&:position) : {})

    def parse_slots
      return [] unless @params.respond_to?(:keys)

      @params.keys.filter_map do |key|
        position = Integer(key.to_s, 10, exception: false)
        raw = @params[key]
        unless position && position.between?(1, @config.max_files)
          @errors << "You can add up to #{@config.max_files} #{'screenshot'.pluralize(@config.max_files)}."
          next
        end
        next unless raw.respond_to?(:keys)

        upload = raw[:file]
        upload = nil if upload.respond_to?(:empty?) && upload.empty?
        Slot.new(position: position, upload: upload, alt: nil, remove: raw[:remove].to_s == "1")
      end.uniq(&:position).sort_by(&:position)
    end

    def plan_slot(slot)
      label = "Screenshot #{slot.position}"
      if slot.alt && slot.alt.length > ShipImage::ALT_MAX
        @errors << "#{label}: the description is too long (the limit is #{ShipImage::ALT_MAX} characters)."
        return
      end

      if slot.upload
        process(slot, label)
      elsif slot.remove
        @removals << slot.position if existing.key?(slot.position)
      elsif slot.alt && existing.key?(slot.position) && existing[slot.position].alt != slot.alt
        @alt_changes[slot.position] = slot.alt
      end
    end

    def process(slot, label)
      unless slot.upload.respond_to?(:tempfile)
        @errors << "#{label}: that wasn't a file we could read."
        return
      end

      processed = Processor.call(slot.upload, config: @config)
      @replacements << Replacement.new(position: slot.position, processed: processed, alt: slot.alt)
    rescue Rejected => error
      @errors << "#{label}: #{error.message}"
    end

    # A new ship made from a rejected one keeps the screenshots the teen left alone.
    def plan_carried(slots)
      return unless @carry_from && @ship.nil?

      by_position = slots.index_by(&:position)
      carried_images.each do |position, image|
        next if position > @config.max_files

        slot = by_position[position]
        next if slot&.upload || slot&.remove

        @carried << [ position, slot&.alt || image.alt ]
      end
    end

    def check_duplicates
      return if @errors.any?

      kept = existing.reject { |position, _| @removals.include?(position) || @replacements.any? { |change| change.position == position } }
      finals = kept.transform_values(&:sha256)
      carried_images.each { |position, image| finals[position] = image.sha256 if @carried.any? { |carried| carried.first == position } }
      @replacements.each { |change| finals[change.position] = change.processed.sha256 }

      finals.group_by { |_, sha| sha }.each_value do |same|
        next if same.size < 2

        positions = same.map(&:first).sort
        @errors << "Screenshot #{positions.last} is the same picture as screenshot #{positions.first}. Each one should be different."
      end
    end

    def store(ship, picture)
      processed = picture.processed
      ShipImage.create!(ImageStore::Slots::SHIP.attributes_for(processed, picture.staged).merge(
        ship: ship, user_id: ship.user_id, position: picture.position, width: processed.width, height: processed.height, alt: picture.alt,
        hack_club_consent_at: picture.consent_at, staff_added: @staff_edit, staff_position: (ShipImage.where(ship_id: ship.id, staff_removed: false).count + 1 if @staff_edit)
      ))
    end

    def staged_keys = Array(@prepared).filter_map { |picture| picture.staged.stored&.key }

    # A caller that skipped `stage!` (the unit tests of the plan, which run with the flag off) gets the Postgres way; with the flag on the
    # objects would have to be put inside the ship's transaction, which is exactly what stage! exists to avoid, so that is a bug.
    def ensure_staged!
      return if @prepared

      raise "ShipImages::Plan#stage! must run before commit! when images are stored in R2" if ImageStore.write_mode == :r2

      stage!
      raise "ShipImages::Plan#stage! failed: #{@errors.join(' ')}" unless @prepared
    end

    # A screenshot of the rejected ship, copied: its bytes read from wherever that row keeps them (R2 or Postgres), one at a time. Nil when staff
    # removed it since the plan was built. Called by `stage!`, so an R2 read never happens inside the ship's transaction.
    def carried_picture(position)
      source = ShipImage.without_content.find_by(ship_id: @carry_from.id, position: position)
      return unless source

      bytes = source.image_bytes
      return unless bytes

      Processed.new(content: bytes, width: source.width, height: source.height, byte_size: source.byte_size, sha256: source.sha256)
    end
  end
end
