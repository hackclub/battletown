module Admin
  # The list of silly boss names for staff (/admin/bosses/names). Each new boss gets a random name from it (Bosses::Pool) and COPIES it, so
  # editing or deleting a name here never renames a boss that exists.
  #
  # One text box, one name a line, pre-filled with the whole list: add a name by typing a new line, paste many at once, remove one by
  # deleting its line. Saving replaces the list in one transaction (it adds the new names and deletes the removed ones). There is also a
  # small "add one" box that appends a single name without touching the rest. Each line is squished, blank lines are dropped, and
  # case-insensitive repeats are collapsed to the first spelling. A line over 60 characters, or a control, invisible or text-direction
  # character in one (BossName::HIDDEN), refuses the whole save with the LINE NUMBERS (never the text) and saves nothing. At most 500 names
  # and 30,000 characters.
  #
  # An empty box never deletes anything (a stray select-all and save must not cost the whole list): it is refused with a message that points
  # to "Remove all names", a separate button that asks for a tick in a box AND a confirmation, and writes its own audit row.
  #
  # Two admins editing at once: the page carries a short fingerprint of the list it showed, and a save made from an older list is refused
  # with the typed text kept (so a long paste is not lost). Every change is recorded in the staff audit trail with counts only, in the same
  # transaction.
  class BossNamesController < BaseController
    MAX_NAMES = 500
    MAX_CHARACTERS = 30_000
    CONFIRM_WORD = "remove".freeze
    EMPTY_MESSAGE = "The box is empty, so nothing was removed and the list is as it was. To remove every name, use \"Remove all names\" under the list.".freeze
    BAD_NAME = "a name is 1 to #{Boss::NAME_LENGTH.max} characters and has no control, invisible or text-direction characters".freeze

    # "the only name" or "all 5 names": the whole list in words, so the remove-all copy never says "all 1 name are".
    def self.whole_list(count) = count == 1 ? "the only name" : "all #{count} #{'name'.pluralize(count)}"

    # What parsing a text box gave: the names to keep, in order, and the line numbers that cannot be saved.
    Parsed = Data.define(:names, :bad_lines)

    def show
      @text = current_names.join("\n")
      @version = fingerprint(current_names)
      @saved_count = current_names.size
    end

    def update
      fields = params.expect(boss_names: %i[names add version]) # a scalar in place of the form is a 400, never a 500
      adding = fields[:add]&.to_s
      return head(:bad_request) if adding.nil? && fields[:names].nil? # a request without the text box must not empty the list
      return refuse(current_names.join("\n"), "Type the name to add.", field: :add, added: adding) if adding && adding.squish.empty?

      text = adding ? (current_names + [ adding ]).join("\n") : fields[:names].to_s
      return refuse(text, "Someone else changed the list while you were editing. Your text is below, unchanged. Check it against the current list, then save again.") if !adding && list_changed?(fields[:version])

      parsed = parse(text)
      problem = problem_with(text, parsed, one: !adding.nil?)
      return refuse_edit(adding, text, problem) if problem
      return refuse(text, EMPTY_MESSAGE) if parsed.names.empty? && current_names.any?

      result = save_list(parsed.names)
      redirect_to admin_boss_names_path, notice: notice_for(result, !adding.nil?), status: :see_other
    rescue ActiveRecord::RecordNotUnique # another admin added the same name a moment ago
      @current_names = nil # the page below must carry the version of the list as it is now, not the one this request started with
      refuse_edit(adding, text, "Someone else changed the list at the same moment, so nothing was saved. Try again.")
    end

    # Removing every name is its own action: a ticked confirmation box (the form also asks in a dialog), and nothing is removed without it.
    def destroy
      return refuse(current_names.join("\n"), "Tick the box to confirm before removing all the names. Nothing was removed.", field: :confirm) if params.dig(:boss_names, :confirm) != CONFIRM_WORD

      removed = BossName.transaction do
        BossName.delete_all.tap { |count| audit_cleared(count) if count.positive? }
      end
      redirect_to admin_boss_names_path, notice: removed.positive? ? "Removed #{self.class.whole_list(removed)}. New bosses are called \"Boss N\" until you add some." : "The list was already empty.", status: :see_other
    end

    private

    def current_names = @current_names ||= BossName.alphabetical.pluck(:name)

    # A short fingerprint of the list the form was drawn from. Only the "replace the list" form has one (adding a name is safe against
    # any other edit).
    def fingerprint(names) = Digest::SHA256.hexdigest(names.map(&:downcase).sort.join("\n")).first(16)

    def list_changed?(version) = version.to_s != fingerprint(current_names)

    # Lines are numbered the way the text box shows them (blank lines count), so "line 7" is the seventh line the admin sees.
    def parse(text)
      seen = {}
      bad = []
      names = text.scrub.split(/\r\n|\r|\n/, -1).each_with_index.filter_map do |line, index|
        name = line.squish
        next if name.empty?
        unless Boss::NAME_LENGTH.cover?(name.length) && !BossName.hidden_characters?(name)
          bad << index + 1
          next
        end
        next if seen[name.downcase]

        seen[name.downcase] = true
        name
      end
      Parsed.new(names: names, bad_lines: bad)
    end

    def problem_with(text, parsed, one:)
      if text.length > MAX_CHARACTERS then "The list is too long: the limit is #{number_with_delimiter(MAX_CHARACTERS)} characters."
      elsif parsed.bad_lines.any? && one then "#{BAD_NAME.upcase_first}. Nothing was changed."
      elsif parsed.bad_lines.any? then bad_lines_message(parsed.bad_lines)
      elsif parsed.names.size > MAX_NAMES then "The list can hold up to #{MAX_NAMES} names and this one has #{parsed.names.size}."
      end
    end

    def bad_lines_message(lines)
      shown = lines.first(10).to_sentence(last_word_connector: " and ")
      more = lines.size > 10 ? " and #{lines.size - 10} more" : ""
      "#{lines.size == 1 ? 'Line' : 'Lines'} #{shown}#{more} #{lines.size == 1 ? 'is' : 'are'} not saved: #{BAD_NAME}. Nothing was changed."
    end

    # Replaces the list with `names` in one transaction. Returns { added:, removed:, total: }. A name that only changed its capital letters keeps
    # its row and takes the new spelling.
    def save_list(names)
      BossName.transaction do
        existing = BossName.all.index_by { |row| row.name.downcase }
        wanted = names.index_by(&:downcase)
        removed = existing.except(*wanted.keys).values
        removed.each(&:destroy!)
        existing.slice(*wanted.keys).each { |key, row| row.update!(name: wanted.fetch(key)) if row.name != wanted.fetch(key) }
        added = wanted.except(*existing.keys).values.each { |name| BossName.create!(name: name) }
        result = { added: added.size, removed: removed.size, total: wanted.size }
        audit(result) if result[:added].positive? || result[:removed].positive?
        result
      end
    end

    def notice_for(result, single)
      return "Added to the list: #{result[:total]} #{'name'.pluralize(result[:total])} now." if single && result[:added].positive?
      return "That name is already in the list." if single
      return "No change: #{result[:total]} #{'name'.pluralize(result[:total])} in the list." if result[:added].zero? && result[:removed].zero?

      "Added #{result[:added]}, removed #{result[:removed]}, #{result[:total]} #{'name'.pluralize(result[:total])} now."
    end

    # A refusal of the "replace the list" box (`adding` nil: its text stays as typed) or of the "add one" box (the rejected name stays in that box).
    def refuse_edit(adding, text, problem)
      return refuse(text, problem) if adding.nil?

      refuse(current_names.join("\n"), problem, field: :add, added: adding)
    end

    # Draws the page again with what the admin typed and the reason (nothing was saved). A refused "add one" gives the whole-list box the saved
    # list back and keeps the rejected text in the add box, which is where the error is shown: the other box was never edited.
    def refuse(text, problem, field: :names, added: nil)
      @problem = problem
      @problem_field = field # :names, :add or :confirm: the box the error belongs to (its anchor and aria-invalid)
      @added = added
      @text = text
      @version = fingerprint(current_names)
      @saved_count = current_names.size # the heading counts the list as it is saved, never the lines of a rejected draft
      render :show, status: :unprocessable_content
    end

    # Counts only: a name is staff-written text and never goes in the trail.
    def audit(counts) = AdminAudit.record!(actor: current_user, action: "boss_names_updated", subject: BossSetting.current, metadata: counts)

    def audit_cleared(count) = AdminAudit.record!(actor: current_user, action: "boss_names_cleared", subject: BossSetting.current, metadata: { removed: count })

    def number_with_delimiter(number) = ActiveSupport::NumberHelper.number_to_delimited(number)
  end
end
