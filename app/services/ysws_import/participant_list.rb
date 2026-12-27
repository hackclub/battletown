module YswsImport
  # Staff load Terra's own list of who took part (YswsParticipant) by pasting emails at /admin/terra. `parse` turns the pasted text into valid, unique, normalized
  # emails (entries may be separated by new lines, commas, semicolons or spaces; a pasted CSV column with a header line such as "email" is fine; each entry is
  # checked as an email and the bad ones are only counted); `load` adds them ("Add to list": never removes) or replaces the list with exactly them
  # ("Replace list"). Removing a person never takes back a bonus already paid: the ledger is untouched. No email is ever logged or audited, only counts.
  module ParticipantList
    MAX_LINES = 20_000
    MAX_BYTES = 2_000_000
    HEADER = /\A"?e-?mails?"?\z/i
    CHUNK = 1000

    Parsed = Data.define(:emails, :skipped, :error)
    Loaded = Data.define(:added, :existing, :skipped, :removed, :error)

    module_function

    def parse(text)
      text = text.to_s
      return Parsed.new(emails: [], skipped: 0, error: "That paste is too large.") if text.bytesize > MAX_BYTES

      lines = text.lines.map(&:strip).reject(&:empty?)
      return Parsed.new(emails: [], skipped: 0, error: "That paste has more than #{MAX_LINES} lines. Load it in smaller pastes.") if lines.size > MAX_LINES

      lines.shift if lines.first.to_s.split(/[\s,;]+/).size == 1 && lines.first.match?(HEADER)
      entries = lines.flat_map { |line| line.split(/[\s,;]+/) }.map { |entry| entry.delete_prefix("<").delete_suffix(">").delete_prefix('"').delete_suffix('"') }.reject(&:empty?)
      valid, invalid = entries.partition { |entry| email?(entry) }
      Parsed.new(emails: valid.map { |entry| YswsShip.normalize(entry) }.uniq, skipped: invalid.size, error: nil)
    end

    def email?(entry) = entry.length <= 254 && entry.match?(URI::MailTo::EMAIL_REGEXP) && entry.split("@").last.include?(".")

    # mode: :add or :replace. Nothing changes when the paste has an error or holds no valid email (a stray empty paste never wipes the list).
    def load(program, text, mode:)
      parsed = parse(text)
      return Loaded.new(added: 0, existing: 0, skipped: parsed.skipped, removed: 0, error: parsed.error) if parsed.error
      return Loaded.new(added: 0, existing: 0, skipped: parsed.skipped, removed: 0, error: "No valid email addresses found in that paste, so nothing changed.") if parsed.emails.empty?

      YswsParticipant.transaction do
        digests = parsed.emails.map { |email| YswsParticipant.digest(email) }.uniq
        held = YswsParticipant.where(ysws: program).pluck(:email_digest).to_set
        fresh = digests.reject { |digest| held.include?(digest) }
        now = Time.current
        fresh.each_slice(CHUNK) { |chunk| YswsParticipant.insert_all(chunk.map { |digest| { ysws: program, email_digest: digest, created_at: now } }, unique_by: %i[ysws email_digest]) }
        gone = mode == :replace ? (held - digests.to_set).to_a : []
        gone.each_slice(CHUNK) { |chunk| YswsParticipant.where(ysws: program, email_digest: chunk).delete_all }
        Loaded.new(added: fresh.size, existing: digests.size - fresh.size, skipped: parsed.skipped, removed: gone.size, error: nil)
      end
    end

    def count(program) = YswsParticipant.where(ysws: program).count
  end
end
