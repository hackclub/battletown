module Admin
  # The engine DMs (Dms): every message with its numbers (/admin/messages), and one message's page (edit): its settings, its variants with a live Slack-style
  # preview against a chosen player, the A/B test (start a new one, pick or clear a winner) and the recent sends. Staff only (a 404 for everyone else), and
  # every change is written to the audit trail with ids, the message's key and counts, never the wording or a player.
  #
  # Nothing here sends to a player. "Send test to me" sends one variant to the signed-in staff member's own Slack id (Dms::TestSender) and nobody else's.
  # A message is never deleted (the sends refer to it): switch it off.
  class MessagesController < BaseController
    before_action :set_message, only: %i[edit update toggle start_test pick_winner clear_winner send_test]

    SENDS_LIMIT = 100
    DECISIONS_LIMIT = 50
    PLAYER_LIMIT = 20
    PLAYER_QUERY_MAX = 100
    SETTINGS = %i[name description trigger audience cooldown_hours max_sends_per_user lane holdout_percent enabled].freeze

    def index
      @health = AdminCache.fetch(:dm_health, today: AdminClock.today.iso8601)
      @messages = DmMessage.includes(:variants).order(enabled: :desc, name: :asc).to_a
      @summaries = Dms::Stats.summaries(@messages)
      @sends = recent_sends(DmSend.all)
      @levels = fatigue_levels(@sends)
      @held_back = DmDecision.where("jsonb_array_length(suppressed) > 0").includes(:user).recent.limit(DECISIONS_LIMIT).to_a
      @swallowed_week = DmDecision.swallowed.where(ran_at: 7.days.ago..).count
    end

    def new
      @message = DmMessage.new(trigger: Dms::Triggers.names.first, audience: "everyone", cooldown_hours: 24, lane: "comfort", holdout_percent: 0)
      @variants = [ @message.variants.build(label: "default", weight: 1, active: true, body: "", buttons: []) ]
      load_page
    end

    def create
      @message = DmMessage.new(settings_params.merge(key: params.dig(:message, :key).to_s.strip))
      @variants = build_variants(@message)
      return render_form(:new) unless save_everything { @message.save! }

      audit!("dm_message_created", @message, variants_count: @variants.size)
      redirect_to edit_admin_message_path(@message), notice: "Made #{@message.name}.#{' It is off until you turn it on.' unless @message.enabled?}", status: :see_other
    end

    def edit
      @variants = @message.variants.to_a
      load_page
    end

    def update
      @message.assign_attributes(settings_params)
      changed = @message.changed - %w[updated_at]
      @variants = build_variants(@message)
      return render_form(:edit) unless save_everything { @message.save! }

      audit!("dm_message_updated", @message, variants_count: @variants.count { |variant| !variant.marked_for_destruction? }, changed: changed.join(","))
      redirect_to edit_admin_message_path(@message), notice: "Saved #{@message.name}.", status: :see_other
    end

    def toggle
      turning_on = !@message.enabled?
      if turning_on && !@message.active_variants.exists?
        return redirect_back_or(admin_messages_path, alert: "#{@message.name} has no active variant yet, so it cannot be turned on.")
      end

      ActiveRecord::Base.transaction do
        @message.update!(enabled: turning_on)
        audit!("dm_message_toggled", @message, enabled: @message.enabled)
      end
      redirect_back_or(admin_messages_path, notice: "#{@message.name} is #{turning_on ? 'on' : 'off'}.")
    end

    # A fresh test: everyone is shuffled again (the assignment hashes test_started_at), the numbers start from zero, and a picked winner is cleared (a winner
    # would ignore the shuffle).
    def start_test
      ActiveRecord::Base.transaction do
        @message.update!(test_started_at: Time.current, winner_variant_id: nil)
        audit!("dm_test_started", @message)
      end
      redirect_to edit_admin_message_path(@message), notice: "Started a new test of #{@message.name}. Everyone is shuffled again and the numbers start from zero.", status: :see_other
    end

    def pick_winner
      variant = @message.variants.find_by(id: params[:variant_id])
      return redirect_to(edit_admin_message_path(@message), alert: "Pick one of this message's variants.", status: :see_other) unless variant
      return redirect_to(edit_admin_message_path(@message), alert: "A variant that is switched off cannot win. Switch it on first.", status: :see_other) unless variant.active?

      ActiveRecord::Base.transaction do
        @message.update!(winner_variant_id: variant.id)
        audit!("dm_winner_picked", @message, variant_id: variant.id)
      end
      redirect_to edit_admin_message_path(@message), notice: "#{variant.label} is the winner: everyone gets it and nobody is held out.", status: :see_other
    end

    def clear_winner
      ActiveRecord::Base.transaction do
        @message.update!(winner_variant_id: nil)
        audit!("dm_winner_cleared", @message)
      end
      redirect_to edit_admin_message_path(@message), notice: "Cleared the winner. The split and the holdout apply again.", status: :see_other
    end

    # The preview of every variant as typed in the form (nothing is saved), for a chosen player or sample data. Changes nothing, so it is not audited.
    def preview
      message = DmMessage.new(key: params.dig(:message, :key).to_s.strip)
      message = DmMessage.find_by(id: params[:message_id]) || message if params[:message_id].present?
      variants = variant_rows
      render partial: "admin/messages/preview", locals: { message: message, variants: variants, values: preview_values(message.key), player: chosen_player }, formats: :html
    end

    # The options of the "preview as" menu for a name typed in the search box: non-staff players only, by display name.
    def players
      render partial: "admin/messages/player_options", locals: { players: find_players(params[:q]), selected: nil }, formats: :html
    end

    def send_test
      variant = @message.variants.find_by(id: params[:variant_id])
      return redirect_to(edit_admin_message_path(@message), alert: "Save the variant first, then send it.", status: :see_other) unless variant

      vars = preview_values(@message.key).values
      result = Dms::TestSender.call(admin: current_user, variant: variant, vars: vars)
      AdminAudit.record!(actor: current_user, action: "dm_test_sent", subject: @message, metadata: { dm_key: @message.key, variant_id: variant.id, delivered: result.ok? })
      redirect_to edit_admin_message_path(@message), (result.ok? ? { notice: result.message } : { alert: result.message }).merge(status: :see_other)
    end

    private

    def set_message = @message = DmMessage.includes(:variants).find(params[:id])

    def settings_params
      fields = params.expect(message: SETTINGS).to_h
      fields["cooldown_hours"] = fields["cooldown_hours"].presence || 0
      fields["holdout_percent"] = fields["holdout_percent"].presence || 0
      fields["max_sends_per_user"] = fields["max_sends_per_user"].presence
      fields["description"] = fields["description"].presence
      fields["name"] = fields["name"].to_s.strip
      fields["enabled"] = ActiveModel::Type::Boolean.new.cast(fields["enabled"]) || false
      fields
    end

    # --- variants, as typed ---

    # The submitted variants (message[variants][<n>][...]) in the order typed, each as `{ id:, label:, body:, weight:, active:, destroy:, buttons: [...] }`,
    # plus the Block Kit box as typed (`blocks_json`, nil when the form had no such box) and what it reads as (`blocks`, or `blocks_error` saying why not).
    def variant_rows
      raw = params.dig(:message, :variants)
      return [] unless raw.respond_to?(:to_unsafe_h)

      raw.to_unsafe_h.sort_by { |index, _| index.to_i }.filter_map do |_, row|
        next unless row.is_a?(Hash)

        blocks_json = row["blocks_json"]&.to_s
        blocks, blocks_error = Dms::BlockKit.parse(blocks_json)
        { id: row["id"].presence&.to_i, label: row["label"].to_s.strip, body: row["body"].to_s.gsub(/\r\n?/, "\n").strip, weight: row["weight"].presence || 1,
          active: ActiveModel::Type::Boolean.new.cast(row["active"]) || false, destroy: row["_destroy"] == "1", buttons: button_rows(row["buttons"]), gifs: gif_rows(row["gifs"]),
          blocks_json: blocks_json, blocks: blocks, blocks_error: blocks_error }
      end
    end

    # The typed GIF pool of a variant: rows with an address and a description; a row left empty is skipped.
    def gif_rows(raw)
      return [] unless raw.is_a?(Hash)

      raw.sort_by { |index, _| index.to_i }.filter_map do |_, gif|
        next unless gif.is_a?(Hash)

        url = gif["url"].to_s.strip
        alt = gif["alt"].to_s.strip
        { "url" => url, "alt" => alt } unless url.empty? && alt.empty?
      end
    end

    def button_rows(raw)
      return [] unless raw.is_a?(Hash)

      raw.sort_by { |index, _| index.to_i }.filter_map do |_, button|
        next unless button.is_a?(Hash)

        kind = button["kind"] == "action" ? "action" : "link"
        target = button["target"].to_s.strip
        next if button["label"].to_s.strip.empty? && target.empty?

        { "label" => button["label"].to_s.strip, "kind" => kind, "style" => button["style"].presence_in(DmVariant::STYLES) }.compact
          .merge(kind == "link" ? { "url_template" => target } : { "action_id" => target, "value_template" => button["value_template"].presence }.compact)
      end
    end

    # The variants of `message` with the typed values applied: existing ones found by id, new ones built, removed ones marked. A variant with Block Kit takes
    # its notification text from the blocks' first words while the text box is empty or still holds the words taken from its saved blocks, so changing the
    # blocks changes it too; words typed over it are kept.
    def build_variants(message)
      rows = variant_rows
      kept_ids = rows.filter_map { |row| row[:id] }
      message.variants.each { |variant| variant.mark_for_destruction unless kept_ids.include?(variant.id) } if message.persisted?
      rows.filter_map do |row|
        variant = row[:id] ? message.variants.detect { |existing| existing.id == row[:id] } : message.variants.build
        next unless variant

        body = row[:body]
        body = Dms::BlockKit.fallback_text(row[:blocks]) if row[:blocks] && (body.empty? || taken_from_blocks?(variant, body))
        variant.assign_attributes(label: row[:label], body: body, weight: row[:weight], active: row[:active], buttons: row[:buttons], gifs: row[:gifs])
        variant.blocks_json = row[:blocks_json] unless row[:blocks_json].nil?
        variant.mark_for_destruction if row[:destroy]
        variant
      end.tap { |built| message.variants.each { |variant| built << variant if variant.marked_for_destruction? && built.exclude?(variant) } }
    end

    # Checks the message and every kept variant first (so the page can list everything wrong at once), then saves them together or not at all.
    def save_everything
      @problems = validation_problems
      return false if @problems.any?

      ActiveRecord::Base.transaction do
        yield
        @variants.each do |variant|
          next variant.destroy! if variant.marked_for_destruction? && variant.persisted?

          variant.save! unless variant.marked_for_destruction?
        end
        raise ActiveRecord::Rollback if @message.enabled? && !@message.active_variants.exists? # checked above; the rows it saw may differ in a race
      end
      true
    rescue ActiveRecord::RecordInvalid => error
      @problems = error.record.errors.full_messages.presence || [ "That was not saved." ]
      false
    end

    def validation_problems
      kept = @variants.reject(&:marked_for_destruction?)
      problems = []
      problems.concat(@message.errors.full_messages.reject { |text| text == "Variants is invalid" }) unless @message.valid?
      kept.each { |variant| variant.valid? || problems.concat(variant.errors.full_messages.map { |text| "Variant #{variant.label.presence || '(no label)'}: #{text}" }) }
      problems << "#{@message.name.presence || 'This message'} cannot be on with no active variant." if @message.enabled? && kept.none?(&:active)
      problems.uniq
    end

    def render_form(template)
      load_page
      render template, status: :unprocessable_content
    end

    def load_page
      @known_variables = Dms::Variables.for_key(@message.key)
      @players = []
    end

    # --- preview ---

    def chosen_player
      return nil if params[:player_id].blank? || params[:player_id] == "sample"

      player_scope.find_by(id: params[:player_id])
    end

    def preview_values(key) = Dms::Variables.values(key, chosen_player)

    def player_scope = User.where.not(hca_uid: AdminAllowlist.uids).where("users.hca_uid NOT LIKE 'sim!%'")

    def find_players(text)
      text = text.to_s.strip.first(PLAYER_QUERY_MAX)
      scope = player_scope.where.not(display_name: [ nil, "" ])
      scope = scope.where("users.display_name ILIKE ?", "%#{User.sanitize_sql_like(text)}%") if text.present?
      scope.order(:display_name, :id).limit(PLAYER_LIMIT).select(:id, :display_name).to_a
    end

    # The text box holds exactly the words the variant's saved blocks gave (a browser sends a text box's line breaks as \r\n).
    def taken_from_blocks?(variant, body) = variant.blocks.present? && body.gsub("\r\n", "\n") == Dms::BlockKit.fallback_text(variant.blocks)

    # --- the page's lists ---

    # The pacing level (normal, quiet, critical-only) of each player in a list of sends, worked out once per player.
    def fatigue_levels(sends)
      sends.map(&:user).uniq.index_with { |user| Dms::Pacing::Fatigue.level(user, now: Time.current) }
    end

    def recent_sends(scope) = scope.includes(:user, :dm_variant, :dm_message).order(created_at: :desc, id: :desc).limit(SENDS_LIMIT).to_a

    def audit!(action, message, **metadata)
      AdminAudit.record!(actor: current_user, action: action, subject: message, metadata: { message_id: message.id, dm_key: message.key }.merge(metadata))
    end

    def redirect_back_or(fallback, **flash)
      redirect_to(fallback, **flash, status: :see_other)
    end
  end
end
