module Nps
  # An answer as the row Airtable gets: a hash of FIELD ID => value for NpsAirtablePush's response, and nothing else. Built at push time, so
  # the email is the one on the person's account now and an answer the prune has already emptied is not sent. Never sent: a user id, name,
  # Slack id, time zone, hours, IP, the response id, or the legacy single comment (it answers neither question).
  #
  #   Nps::AirtableRow.fields(push)         # => { "fldScore" => 9, "fldProgram" => [ "recProgram" ], "fldEmail" => "player@example.com", ... }
  #   Nps::AirtableRow.update_fields(push)  # => { "fldScore" => 9, "fldDoingWell" => "...", "fldAnsweredAt" => "..." } (an update's part)
  #
  # A value that is nil (no score yet, an empty box) is left out, so an update never empties a field in Airtable.
  # A logical name with no field mapped in config/airtable.yml is left out (Airtable::Config#gaps names them).
  module AirtableRow
    MARKDOWN = /[\\`*_~\[\]<>]/
    LINE_START = /\A([#+\-!|]|\d+[.)])/

    module_function

    def fields(push, config: Airtable::Config.current)
      response = push.nps_response
      row = {
        score: response.score,
        program: [ config.program_record_id ],
        email: email(response.user),
        doing_well: text(response.doing_well),
        improve: text(response.improve),
        answered_at: response.last_answer_at.utc.iso8601(3), # the latest answer: text added later counts too
        marker: ("#{config.tag},#{push.marker(config)}" if config.marker?)
      }
      row.each_with_object({}) do |(name, value), fields|
        id = config.field(name)
        fields[id] = value if id && !value.nil?
      end
    end

    # What an update of the entry's row sends: the answer's fields only (Airtable::Client::UPDATE_FIELDS), never the program, email or marker.
    def update_fields(push, config: Airtable::Config.current)
      ids = Airtable::Client::UPDATE_FIELDS.filter_map { |name| config.field(name) }
      fields(push, config: config).slice(*ids)
    end

    # The address on the account, when it looks like one (Airtable refuses the whole request over a bad address, and a missing one costs
    # nothing: the answer still goes).
    def email(user)
      address = user.email.to_s.strip
      address if address.present? && address.length <= 254 && address.match?(URI::MailTo::EMAIL_REGEXP)
    end

    # The two answers are rich text fields, which read Markdown: punctuation that would turn into formatting gets a backslash, so the words
    # arrive as typed. (Typed text is one line: NpsResponse.clean_text has already turned control characters into spaces.)
    def text(answer)
      return nil if answer.blank?

      escaped = answer.gsub(MARKDOWN) { |char| "\\#{char}" }
      escaped.sub(LINE_START) { |start| start.match?(/\A\d/) ? start.sub(/[.)]\z/) { |mark| "\\#{mark}" } : "\\#{start}" }
    end
  end
end
