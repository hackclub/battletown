module Admin
  # The boss picture library for staff (/admin/bosses/images). Each new boss gets a random ENABLED picture from here (Bosses::Pool), so the
  # page is built for adding many at once: one upload takes several files (up to `boss_art.max_files_per_upload`), they are saved in one
  # step and enabled at once, with an optional description shared by the whole batch (empty means the generic "A boss"). Staff can then
  # give each picture its own description, switch it off, or delete it while no boss has used it.
  #
  # Every file goes through the same safe re-encode as shop pictures (ShipImages::Processor with Bosses::ArtConfig) BEFORE any database
  # transaction opens (it is CPU-bound and synchronous). A file that cannot be used is reported by its position and name in the alert, and
  # the good files of the same upload are still saved: one bad picture never costs the other four. The original upload is never kept, and its
  # file name is shown to the admin who sent it only, never stored or audited. The same picture twice is skipped ("already in the library").
  # Too many files, a full library or no file at all is a 422 and nothing is saved. The room is checked again under a lock (BossImage.
  # with_library_lock) right before saving, so uploads that arrive together cannot overrun the cap. A description with a control character
  # (NUL included) or a text-direction override is a 422 as well, never an error page.
  #
  # `show` serves a thumbnail to staff only (the public route is keyed by boss id, see BossArtsController); its URL carries `?v=<hash prefix>`
  # like the public one, so a day-long cache can never show an old picture. Two admins saving the same
  # picture at once are caught by `lock_version`. Every change is recorded in the staff audit trail (AdminAudit) in the same transaction,
  # with ids, sizes and field names only: never a description or a file name. Lists never load picture bytes.
  class BossImagesController < BaseController
    def index
      load_library
    end

    def show
      image = BossImage.without_content.find_by(id: params[:id])
      raise ActionController::RoutingError, "Not Found" unless image

      response.headers["X-Content-Type-Options"] = "nosniff"
      response.headers["Content-Security-Policy"] = "sandbox"
      expires_in 1.day, public: false # this one action may be cached by the staff member's own browser, unlike the rest of /admin
      return unless stale?(etag: image.sha256, public: false)

      send_data BossImage.content_for(image.id), type: BossImage::CONTENT_TYPE, disposition: "inline"
    end

    def create
      files = uploaded_files
      alt = upload_field(:alt).then { |value| value.is_a?(String) ? value.squish : "" }
      problem = refusal_for(files, alt)
      return refuse_upload([ problem ]) if problem

      processed, rejected = process_files(files)
      saved, skipped = store(processed, alt)
      return refuse_upload([ no_room_message ]) if saved == :full
      return refuse_upload(rejected + skipped) if saved.zero? && (rejected + skipped).any?

      redirect_to admin_boss_images_path, notice: upload_notice(saved), alert: upload_alert(rejected + skipped), status: :see_other
    end

    def update
      raise ActiveRecord::StaleObjectError.new(image, "update") if update_params[:lock_version].blank?

      cleared_alt = update_params.key?(:alt) && update_params[:alt].to_s.squish.empty?
      image.assign_attributes(update_params)
      saved = BossImage.transaction do
        raise ActiveRecord::Rollback unless image.save

        changed = image.saved_changes.keys & %w[alt enabled]
        audit("boss_image_updated", image, boss_image_id: image.id, enabled: image.enabled, changed: changed.join(" ")) if changed.any?
        changed
      end

      if saved.nil?
        @problems = image.errors.full_messages
        load_library
        render :index, status: :unprocessable_content
      else
        redirect_to admin_boss_images_path(anchor: "picture-#{image.id}"), notice: update_notice(saved, cleared_alt), status: :see_other
      end
    rescue ActiveRecord::StaleObjectError, ActiveModel::RangeError # an absurd lock_version cannot match the row either
      redirect_to admin_boss_images_path(anchor: "picture-#{params[:id].to_i}"), alert: "Someone else changed that picture while you were editing. The page now shows their version: make your change again.", status: :see_other
    end

    def destroy
      used = image.bosses.count
      return redirect_to(admin_boss_images_path, alert: in_use_message(used), status: :see_other) if used.positive?

      BossImage.transaction do
        image.destroy!
        audit("boss_image_removed", image, boss_image_id: image.id, byte_size: image.byte_size, width: image.width, height: image.height)
      end
      redirect_to admin_boss_images_path, notice: "Deleted the picture.", status: :see_other
    rescue ActiveRecord::InvalidForeignKey # a boss spawned with it between the check and the delete: the database is the backstop
      redirect_to admin_boss_images_path, alert: in_use_message(image.bosses.count), status: :see_other
    end

    private

    # Without the bytes: neither a list, an edit nor a delete needs them.
    def image = @image ||= BossImage.without_content.find(params[:id])

    def update_params = params.expect(boss_image: %i[alt enabled lock_version])

    # The page's data: the pictures newest first (the library holds at most `max_library_images`, so no pager) and how many bosses used each.
    def load_library
      @config = Bosses::ArtConfig.current
      @images = BossImage.without_content.newest_first.to_a
      @uses = Boss.where(boss_image_id: @images.map(&:id)).group(:boss_image_id).count
      @enabled_total = @images.count(&:enabled)
    end

    # `boss_image[files][]`, kept to real uploads. Anything else in the list (a string typed by hand) is counted as a file we could not read.
    def uploaded_files
      files = upload_field(:files)
      files = [ files ] if files.respond_to?(:tempfile)
      files.is_a?(Array) ? files.compact_blank : [] # a hash or a string where the list should be is "no files", never an error page
    end

    # One field of the upload form, or nil. `boss_image` itself may arrive as anything (a string, say) from a hand-made request.
    def upload_field(key)
      form = params[:boss_image]
      form[key] if form.is_a?(ActionController::Parameters)
    end

    # Why the whole upload is refused, or nil. Nothing has been read or saved at this point.
    def refusal_for(files, alt)
      limits = Bosses::ArtConfig.current
      room = limits.max_library_images - BossImage.count
      if files.empty? then "Choose at least one picture."
      elsif files.size > limits.max_files_per_upload then "You can add up to #{limits.max_files_per_upload} pictures at a time. You chose #{files.size}: add them in more than one go."
      elsif room < files.size then no_room_message(room)
      elsif alt.length > BossImage::ALT_MAX then "The description can be up to #{BossImage::ALT_MAX} characters."
      elsif BossImage.unsafe_alt?(alt) then "The description #{BossImage::UNSAFE_ALT_MESSAGE}."
      end
    end

    def no_room_message(room = [ Bosses::ArtConfig.current.max_library_images - BossImage.count, 0 ].max)
      "The library holds at most #{Bosses::ArtConfig.current.max_library_images} pictures and has room for #{[ room, 0 ].max} more. Delete some you no longer use first."
    end

    # Runs every file through the Processor, outside any transaction. Returns [[position, name, Processed], ...] and the rejection messages.
    def process_files(files)
      rejected = []
      processed = files.each_with_index.filter_map do |upload, index|
        name = label_for(upload, index)
        if upload.respond_to?(:tempfile)
          [ name, ShipImages::Processor.call(upload, config: Bosses::ArtConfig.current) ]
        else
          rejected << "#{name}: That wasn't a file we could read."
          nil
        end
      rescue ShipImages::Rejected => error
        rejected << "#{name}: #{error.message}"
        nil
      end
      [ processed, rejected ]
    end

    # "Picture 2 (castle.png)": the position first, so two files with the same name can still be told apart. Shown to the admin only.
    def label_for(upload, index)
      original = upload.respond_to?(:original_filename) ? upload.original_filename.to_s.scrub.squish.first(60) : ""
      original.present? ? "Picture #{index + 1} (#{original})" : "Picture #{index + 1}"
    end

    # Saves the good pictures in ONE transaction, one audit row each, under the library lock: the room is counted again once the lock is held
    # (another upload may have taken it since `refusal_for`), and if the new pictures no longer fit none is saved. A picture whose hash is
    # already in the library is skipped (the same file twice in one upload counts too, and so does another admin adding it a moment ago: the
    # unique index is the backstop). Returns [how many were saved (or :full), the skip messages].
    def store(processed, alt)
      saved = 0
      skipped = []
      BossImage.with_library_lock do |room|
        fresh = processed.map { |_, picture| picture.sha256 }.uniq.count { |sha| !BossImage.exists?(sha256: sha) }
        if fresh > room
          saved = :full
        else
          processed.each do |name, picture|
            if !BossImage.exists?(sha256: picture.sha256) && create_one(picture, alt)
              saved += 1
            else
              skipped << "#{name}: Already in the library."
            end
          end
        end
      end
      [ saved, skipped ]
    end

    def create_one(picture, alt)
      BossImage.transaction(requires_new: true) do
        created = BossImage.new(alt: alt)
        created.attach(picture)
        created.save!
        audit("boss_image_added", created, boss_image_id: created.id, byte_size: created.byte_size, width: created.width, height: created.height, enabled: created.enabled)
        true
      end
    rescue ActiveRecord::RecordNotUnique
      false
    end

    # What the flash says about a save: the description's reset is spelled out, because it happens without the admin typing anything.
    def update_notice(changed, cleared_alt)
      reset = "The description was reset to the default, #{BossImage::DEFAULT_ALT}."
      kept = "The description was empty, so it stays the default, #{BossImage::DEFAULT_ALT}." # it already was the default: nothing was reset
      if changed.empty? then cleared_alt ? "#{kept} Nothing else changed." : "Nothing to change."
      elsif !cleared_alt then "Saved the picture."
      elsif changed == [ "alt" ] then reset
      elsif changed.include?("alt") then "Saved the picture. #{reset}"
      else "Saved the picture. #{kept}"
      end
    end

    def upload_notice(saved)
      return if saved.zero?

      "Added #{saved} #{'picture'.pluralize(saved)}. #{saved == 1 ? 'It is' : 'They are'} in the pool for the next boss."
    end

    def upload_alert(problems)
      return if problems.empty?

      "Not added: #{problems.join(' ')}".truncate(1200) # the flash travels in the session cookie, which holds about 4 KB
    end

    # A refused upload re-draws the library page with the reasons (and keeps the status honest: nothing was saved).
    def refuse_upload(problems)
      @problems = problems
      load_library
      render :index, status: :unprocessable_content
    end

    def in_use_message(count) = "That picture was used by #{count} #{'boss'.pluralize(count)}, so it can't be deleted. Switch it off instead and no new boss will get it."

    # Ids, sizes and field names only: never a description or a file name.
    def audit(action, subject, **metadata)
      AdminAudit.record!(actor: current_user, action: action, subject: subject, metadata: metadata)
    end
  end
end
