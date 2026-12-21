module AdminMcp::Tools::Ships
  # Ships a player has not sent are theirs alone: no tool lists or opens a draft (Admin::ShipsController#visible).
  def self.visible = Ships::ReviewContext.visible

  # What every ship write checks first: the ship is waiting, and it is not the caller's own (Ships::Approve::OWN_SHIP_MESSAGE).
  def self.open_for_review!(ship, caller)
    raise AdminMcp::Refused, Ships::Approve::OWN_SHIP_MESSAGE if ship.user_id == caller.user.id
    raise AdminMcp::Refused, "This ship is not waiting for review (it is #{ship.status})." unless ship.status_submitted?
  end

  # The review queue (/admin/ships): the waiting ships, oldest first, unless another status is asked for.
  class FindShips < AdminMcp::Tool
    STATUSES = %w[submitted approved changes_needed rejected withdrawn all].freeze

    reads "find_ships", "Find ships",
          "Ships as the review queue lists them: who (display name and user id), the project, status, when it was sent, coded hours and its window, " \
          "who reviewed it and who has it open now. status picks submitted (default: the queue, oldest first), approved, changes_needed, rejected, " \
          "withdrawn or all (newest first). Drafts are the player's own and never listed. Answers { total, waiting, ships }; get_ship opens one in full.",
          { status: { type: "string", enum: STATUSES, description: "Default submitted (waiting for review)." },
            project_id: { type: "integer", description: "Only this project's ships." },
            user_id: { type: "integer", description: "Only this person's ships." },
            tutorial_based: { type: "boolean", description: "True for only the ships whose player said they started from a tutorial." },
            **AdminMcp::Tool::PAGE }

    def self.run(args, _caller)
      status = args[:status].presence_in(STATUSES) || "submitted"
      ships = AdminMcp::Tools::Ships.visible.includes(:user, :project, :reviewer, :claimed_by)
      ships = ships.where(status: status) unless status == "all"
      ships = status == "submitted" ? ships.review_order : ships.newest_first
      ships = ships.where(project_id: args[:project_id]) if args[:project_id]
      ships = ships.where(user_id: args[:user_id]) if args[:user_id]
      ships = ships.where(tutorial_based: true) if args[:tutorial_based] == true
      total, rows = page(ships, args)
      { total: total, waiting: Ship.waiting.count, ships: rows.map { AdminMcp::Present.ship(it) } }
    end
  end

  # Everything the review page shows about one ship, in one call: what a pre-review needs.
  class GetShip < AdminMcp::Tool
    reads "get_ship", "Get one ship for review",
          "A ship in full, as the review page shows it, for reviewing or pre-reviewing it: what the player sent (description, playable link, repository, " \
          "the tutorial answer, screenshots: get_ship_screenshot shows one), the player (display name and id, verification, eligibility, their other ships), " \
          "coded hours per day and per Hackatime project, the limits on them (AI coding, art, Lapse) and the most hours the rules allow, the repository " \
          "(public or not, the README's own text (up to 20,000 characters, `truncated` says if cut; `readme.error` says why it could not be fetched), its size in bytes, fork or template, the commit timeline with coded time between commits), the originality signals, the repository's OWNERSHIP (its owner against the player's GitHub login, and the player's commits against others', in the window and overall), the CODE RANGE (base_sha..head_sha, compare_url, the files changed: what this ship added, for a clone and `git diff`), the Hackatime spans (longest stretch and idle gap; per-file/language/branch is said to be unavailable), Lapse " \
          "recordings, the quests attached with the player's notes, what stands in the way of approving, and the CHECKLIST: every check on the page in order " \
          "(key, question, evidence_available: which get_ship fields answer it and what needs a look outside the MCP, fail_todo is the to-do a No asks for (for a severe check, the reason the rejection gives), required, severe (a No means Reject: the AI check is severe, so over a third AI is a rejection), auto_answer when the app answers it, carried when an earlier ship's Yes " \
          "still holds, reviewer_answer from a reviewer's saved draft, suggested and suggested_reason from a pre-review). Also the current review draft. " \
          "With the fraud_check flag on, `fraud`: Fraudy's verdict per Hackatime project (level in words, human, AI and counted hours, the Fraudy link, `pending` while it is still asking). Unusual is not proof. " \
          "For a ship in review it asks Hackatime for the AI coding and art time once, as opening the page does; it reads GitHub and Lapse, so it can take a few seconds.",
          { ship_id: { type: "integer", description: "The ship ID." } }, required: %w[ship_id]

    def self.run(args, _caller)
      ship = AdminMcp::Tools::Ships.visible.includes(:user, :project, :reviewer, :claimed_by).find(args[:ship_id]).show_snapshot_edits!
      Ships::AiCoding.fetch!(ship)
      review = Ships::ReviewContext.new(ship)
      activity = Ships::RepoActivity.call(ship)
      originality = Ships::Originality.call(ship, info: activity[:info])
      lapse = Lapse.timelapses(ship.user, projects: ship.hackatime_projects, from: Time.zone.at(activity[:from].to_f), to: Time.zone.at(activity[:to].to_f))
      limits = Ships::Limits.for(ship)
      AdminMcp::Present.ship(ship).merge(
        ship_number: review.ship_number, review_page: Rails.application.routes.url_helpers.admin_ship_path(ship),
        submission: submission(ship), player: player(ship), hours: hours(ship),
        limits: { coded: limits.coded / 3600.0, ai_coding: limits.ai_coding / 3600.0, hackatime_ai: limits.hackatime_ai / 3600.0, art: limits.art / 3600.0,
                  lapse_recorded: limits.lapse_recorded / 3600.0, lapse_coding: limits.lapse_coding / 3600.0, most_to_approve: limits.most / 3600.0,
                  cut: limits.cut?, over_a_third_ai: limits.over_third?, reason: limits.reason,
                  reviewer_ai_hours: ship.reviewer_ai_hours&.to_f, reviewer_ai_reason: ship.reviewer_ai_reason, reviewer_art_hours: ship.reviewer_art_hours&.to_f },
        repository: repository(activity, Ships::Readme.call(ship, format: :text), Ships::RepoOwnership.call(ship, activity)), hackatime: hackatime(activity), code_range: Ships::CodeRange.call(ship, activity), originality: originality, lapse_recordings: lapse.rows.map { it.slice(:name, :at, :duration, :url) }, lapse_checked: lapse.known,
        screenshots: screenshots(ship), quests: quests(review),
        approval_blockers: Ships::ApprovalBlockers.call(ship).map { { key: it.key, message: it.message, overridable: it.overridable, links: it.links.map(&:last) } },
        checklist: checklist(ship, review, activity, originality),
        review_draft: ship.review_draft, review_draft_updated_at: ship.review_draft_updated_at, review_draft_updated_by: AdminMcp::Present.staff(ship.review_draft_updated_by),
        decision: decision(ship),
        **fraud_entry(ship),
        other_ships: review.history.reject { it.id == ship.id }.map { { id: it.id, status: it.status, coded_hours: AdminMcp::Present.hours(it.coded_seconds), submitted_at: it.submitted_at } }
      )
    end

    # Fraudy's verdict per Hackatime project, only with the fraud_check flag on. It asks (a background job: this call does not wait) for a ship that is
    # waiting for review, and reads what is already known. Nothing at all with the flag off.
    FRAUD_NOTE = "From Fraudy. Unusual is not proof: the reviewer still decides. If pending is true, read the ship again in a minute.".freeze

    def self.fraud_entry(ship)
      return {} unless Ships::FraudCheck.enabled?

      Ships::FraudCheck.request(ship) if ship.status_submitted?
      rows = Ships::FraudCheck.status(ship)
      { fraud: { note: FRAUD_NOTE, pending: rows.any? { it[:state] == "pending" },
                 projects: rows.map do |row|
                   { project: row[:project], state: row[:state], level: row[:label],
                     human_hours: row[:human_seconds]&.then { AdminMcp::Present.hours(it) }, ai_hours: row[:ai_seconds]&.then { AdminMcp::Present.hours(it) },
                     counted_hours: row[:recommended_total_seconds]&.then { AdminMcp::Present.hours(it) },
                     error: (row[:message] if %w[error no_repo].include?(row[:state])), fraudy_url: row[:url] }.compact
                 end } }
    end

    def self.submission(ship)
      { description: ship.description, repo_url: ship.repo_url, demo_url: ship.demo_url.presence, tutorial_based: ship.tutorial_based,
        made_it_own: ship.made_it_own, tutorial_url: ship.tutorial_url, hackatime_projects: ship.hackatime_projects,
        staff_corrected_fields: (ship.snapshot_edits || {}).keys, todos_done: ship.todos_done, confirmations: ship.confirmations }
    end

    def self.player(ship)
      user = ship.user
      { id: user.id, display_name: user.display_name.presence, verification_status: user.verification_status, ysws_eligible: user.ysws_eligible,
        project: { id: ship.project_id, name: ship.project.name, kind: ship.project.kind, review_status: ship.project.review_status },
        github_connected: user.github_connection.present?, github_opted_out: user.github_opted_out?,
        other_projects_ships: AdminMcp::Tools::Ships.visible.where(user_id: user.id).where.not(project_id: ship.project_id).order(submitted_at: :desc).limit(10)
                                                    .map { { id: it.id, project_id: it.project_id, status: it.status } } }
    end

    def self.hours(ship)
      { coded: AdminMcp::Present.hours(ship.coded_seconds), window: { from: ship.window_start_date, to: ship.window_end_date },
        per_day: ship.daily_seconds_by_date.transform_values { AdminMcp::Present.hours(it) },
        per_hackatime_project: Ships::ReviewContext.hackatime_hours(ship).to_h { |name, seconds| [ name, AdminMcp::Present.hours(seconds) ] } }
    end

    def self.repository(activity, readme, ownership)
      { status: activity[:repo], source: activity[:source], readme_bytes: activity[:readme], readme: readme, ownership: ownership, info: activity[:info],
        all_authors: activity[:all_authors], others_commits: activity[:others_commits],
        window: { from: Time.zone.at(activity[:from].to_f).utc.iso8601, to: Time.zone.at(activity[:to].to_f).utc.iso8601 },
        hackatime_spans_known: !activity[:spans].nil?, uncommitted_hours: activity[:uncommitted]&.then { (it / 3600.0).round(2) },
        commits: Array(activity[:commits]).map do |commit|
          { sha: commit[:short], message: commit[:message], body: commit[:body].presence, at: Time.zone.at(commit[:at].to_f).utc.iso8601,
            coded_hours_before: commit[:seconds]&.then { (it / 3600.0).round(2) }, additions: commit[:additions], deletions: commit[:deletions] }
        end }
    end

    # What Hackatime gives beyond hours per day: the heartbeat spans of the ship's projects inside its window (nil when Hackatime cannot say), with the longest
    # stretch and the longest idle gap between spans worked out. Per-file, per-language and per-branch activity is NOT fetched by any service here: said so.
    def self.hackatime(activity)
      spans = activity[:spans]
      unavailable = "Not fetched: no service in this app reads Hackatime's per-file, per-language or per-branch activity. Do not treat it as checked."
      base = { per_file: { unavailable: unavailable }, per_language: { unavailable: unavailable }, per_branch: { unavailable: unavailable } }
      return base.merge(spans_known: false, spans: nil, spans_unavailable: "Hackatime would not say (no connection, the live source is off, or an error), so idle blocks cannot be seen.") if spans.nil?

      sorted = spans.sort_by(&:first)
      gaps = sorted.each_cons(2).map { |a, b| b.first - a.last }.select(&:positive?)
      base.merge(spans_known: true, span_count: sorted.size, longest_span_hours: sorted.map { it.last - it.first }.max&.then { (it / 3600.0).round(2) },
                 longest_gap_hours: gaps.max&.then { (it / 3600.0).round(2) },
                 spans: sorted.first(200).map { |from, to| { from: Time.zone.at(from).utc.iso8601, to: Time.zone.at(to).utc.iso8601, hours: ((to - from) / 3600.0).round(2) } },
                 spans_cut: sorted.size > 200)
    end

    # The pictures as the review page shows them (staff additions included, staff removals left out). get_ship_screenshot sends one.
    def self.screenshots(ship)
      return [] unless Features.enabled?(:ship_screenshots)

      ship.staff_images.map { { position: it.position, alt: it.alt_text(ship.project.name), width: it.width, height: it.height, staff_added: it.staff_added } }
    end

    def self.quests(review)
      review.attached_quests.map do |row|
        { quest_id: row.quest_id, title: row.quest.title, description: row.quest.description, difficulty: row.quest.difficulty, player_note: row.note,
          confirmed: row.confirmed_at.present?, already_counted_on_another_ship: review.already_counted.include?(row.quest_id) }
      end
    end

    # Each check of the page, with every answer it can already have: the app's own (as the page fills it in), an earlier ship's that still holds,
    # a reviewer's saved one and a pre-review's suggestion.
    def self.checklist(ship, review, activity, originality)
      draft = ship.review_draft || {}
      carry = review.carry || {}
      carried = (carry[:answers] || {}).dup
      carried["readme"] = nil if !carry[:readme].nil? && carry[:readme] == activity[:readme]
      review.checklist.map do |check|
        auto = check.auto || activity_answer(check.auto_source, activity, originality)
        { key: check.key, group: check.group, question: check.question, fail_todo: check.fail, required: check.required, severe: check.severe,
          quest_id: check.quest_id, evidence_available: AdminMcp::CheckEvidence.for_key(check.key), auto_answer: auto, auto_source: check.auto_source,
          carried: (carried.key?(check.key) ? { answer: "yes", from_ship: carry[:from], note: carried[check.key] } : nil),
          reviewer_answer: draft.dig("answers", check.key), suggested: draft.dig("suggested", check.key), suggested_reason: draft.dig("reasons", check.key) }
      end
    end

    # The answers the page fills in once the review activity loads (review_checklist_controller.js applyActivity). The commit cadence is left to the
    # reader: the commits are in `repository`.
    def self.activity_answer(source, activity, originality)
      case source
      when "repo" then { "public" => "yes", "private" => "no" }[activity[:repo]]
      when "originality" then { "flagged" => "no", "clear" => "yes" }[originality[:status]]
      end
    end

    def self.decision(ship)
      { reviewer: AdminMcp::Present.staff(ship.reviewer), reviewed_at: ship.reviewed_at, approved_hours: (AdminMcp::Present.hours(ship.approved_seconds) if ship.approved_seconds),
        approved_hours_reason: ship.approved_hours_reason, approval_message: ship.approval_message, next_time_todos: ship.next_time_todos, technical_features: ship.technical_features, reason_or_todos: ship.rejection_reason,
        review_todos: ship.review_todos, approval_overrides: ship.approval_overrides }
    end
  end

  # One screenshot as an image, for a reviewer (or Claude) to look at.
  class GetShipScreenshot < AdminMcp::Tool
    MAX_BYTES = 5.megabytes

    reads "get_ship_screenshot", "Look at a ship's screenshot",
          "One of a ship's screenshots (positions from get_ship's screenshots), as an image (WebP), the same picture the review page shows.",
          { ship_id: { type: "integer", description: "The ship ID." },
            position: { type: "integer", minimum: 1, maximum: 10, description: "The screenshot's position, from get_ship." } },
          required: %w[ship_id position]

    def self.run(args, _caller)
      raise AdminMcp::Refused, "Ship screenshots are switched off." unless Features.enabled?(:ship_screenshots)

      ship = AdminMcp::Tools::Ships.visible.find(args[:ship_id])
      image = ship.staff_images.find_by!(position: args[:position])
      bytes = ImageStore::Slots::SHIP.read(image) or raise AdminMcp::Refused, "That picture's bytes are gone."
      raise AdminMcp::Refused, "That picture is too large to send." if bytes.bytesize > MAX_BYTES

      success({ ship_id: ship.id, position: image.position, alt: image.alt_text(ship.project.name), width: image.width, height: image.height },
              images: [ { data: Base64.strict_encode64(bytes), mime_type: ShipImage::CONTENT_TYPE } ])
    rescue ImageStore::Error
      raise AdminMcp::Refused, "Image storage did not answer. Try again in a moment."
    end
  end

  # A pre-review: Claude's answers for the checklist, written into the ship's review draft for a reviewer to check and send.
  class PrereviewShip < AdminMcp::Tool
    writes "prereview_ship", "Pre-review a ship",
           "Saves suggested answers for a waiting ship's checklist into its review draft, without deciding anything: the reviewer opens the ship and sees each " \
           "suggestion tagged \"(Claude: reason)\", changes any with the usual Change button, and presses Send themselves. answers maps check keys (from get_ship's " \
           "checklist) to { answer: yes, no or clear, reason: one line }: clear withdraws YOUR earlier suggestion for that check (a reviewer's answer is never touched). todos is the Changes needed list (one short to-do each, in the player's terms: get_ship's " \
           "fail_todo is the usual wording), next_time_todos is for an Approve with a small fault (what to ask for on their next ship; the ship stays approved), and technical_features the approval's technical features. A check a reviewer already answered, and a to-do note or " \
           "technical features a reviewer typed or edited, are never replaced: they come back in answered_by_reviewer and kept_reviewers. A to-do note or technical features " \
           "an earlier pre-review wrote and nobody has edited ARE replaced by the new ones. The same call twice " \
           "changes nothing. Nobody is told. Answers { suggested, unchanged, withdrawn, answered_by_reviewer, unknown, todos, next_time_todos, technical_features, draft }.",
           { ship_id: { type: "integer", description: "The ship ID." },
             answers: { type: "object", description: "Check key => { answer: \"yes\" | \"no\" | \"clear\" (withdraw your suggestion), reason: one line, at most #{Ships::ReviewDraft::REASON_MAX} characters }.",
                        additionalProperties: { type: "object", properties: { answer: { type: "string", enum: [ *Ships::ReviewDraft::ANSWERS, Ships::ReviewDraft::CLEAR ] }, reason: { type: "string", maxLength: Ships::ReviewDraft::REASON_MAX } },
                                                required: %w[answer] } },
             todos: { type: "array", items: { type: "string" }, maxItems: Ship::TODO_MAX, description: "The to-do list for Changes needed, one thing each." },
             next_time_todos: { type: "array", items: { type: "string" }, maxItems: Ship::TODO_MAX, description: "For an APPROVAL with a small fault: what to ask for on their NEXT ship, one thing each (e.g. \"Upload a new screenshot of what this ship added next time\"). The ship stays approved and paid; these become checks on the next review. Fills the Approve box \"Changes for next time\"." },
             technical_features: { type: "string", maxLength: Ship::DESCRIPTION_MAX, description: "What is technically interesting: the hard parts, libraries, algorithms, hardware." } },
           required: %w[ship_id]

    def self.run(args, caller)
      ship = AdminMcp::Tools::Ships.visible.includes(:user, :project).find(args[:ship_id])
      AdminMcp::Tools::Ships.open_for_review!(ship, caller)
      keys = Ships::ReviewContext.new(ship).checklist.map(&:key)
      result = Ships::ReviewDraft.suggest!(ship, answers: args[:answers] || {}, keys: keys, by: caller.user, todos: args[:todos], technical_features: args[:technical_features], next_time_todos: args[:next_time_todos])
      if result.changed
        AdminAudit.record!(actor: caller.user, action: "ship_prereviewed", subject: ship,
                           metadata: { ship_id: ship.id, suggested: result.suggested.join(",").first(200), answered_by_reviewer: result.answered_by_reviewer.join(",").first(200),
                                       todos: result.note, next_time_todos: result.next_time_todos, technical_features: result.technical_features })
      end
      { suggested: result.suggested, unchanged: result.unchanged, withdrawn: result.withdrawn, answered_by_reviewer: result.answered_by_reviewer, unknown: result.unknown,
        todos: result.note, next_time_todos: result.next_time_todos, technical_features: result.technical_features, draft: result.draft }
    rescue Ships::ReviewDraft::Invalid => error
      raise AdminMcp::Refused, error.message
    rescue Ships::ReviewDraft::TooLarge
      raise AdminMcp::Refused, "The draft would be too large. Shorten the reasons or the to-dos."
    end
  end

  # The review page's AI coding override (Admin::ShipsController#reviewer_ai): AI coding set above Hackatime's figure, with what looked AI-generated.
  class SetReviewerAi < AdminMcp::Tool
    writes "set_reviewer_ai", "Set a ship's AI coding hours",
           "Sets the AI coding hours a reviewer saw above Hackatime's figure, with what looked AI-generated, as the review page's AI coding box does " \
           "(Ships::AiCoding). The limits, and so the most hours the ship can be approved for, change at once. An empty hours value goes back to Hackatime's " \
           "figure. Only a waiting ship that is not your own. Answers { saved, limits }.",
           { ship_id: { type: "integer", description: "The ship ID." },
             hours: { type: "string", description: "AI coding hours, such as \"2.5\", or \"\" for Hackatime's figure." },
             reason: { type: "string", maxLength: AdminMcp::Tool::AUDIT_TEXT_MAX, description: "What looked AI-generated, in a line." } },
           required: %w[ship_id hours]

    def self.run(args, caller)
      ship = AdminMcp::Tools::Ships.visible.find(args[:ship_id])
      AdminMcp::Tools::Ships.open_for_review!(ship, caller)
      ActiveRecord::Base.transaction do
        raise AdminMcp::Refused, "Not saved: #{ship.errors.full_messages.first || 'AI coding was not changed'}." unless Ships::AiCoding.set_reviewer_ai!(ship, args[:hours].to_s, text(args[:reason], max: AdminMcp::Tool::AUDIT_TEXT_MAX))

        AdminAudit.record!(actor: caller.user, action: "ship_ai_coding_set", subject: ship,
                           metadata: { ship_id: ship.id, hackatime_seconds: ship.ai_coding_seconds.to_i, reviewer_ai_hours: ship.reviewer_ai_hours&.to_s, reason: ship.reviewer_ai_reason.to_s })
      end
      AdminMcp::Tools::Ships::SetReviewerFigures.answer(ship)
    end
  end

  # The review page's hours slider handles (Admin::ShipsController#reviewer_figures): AI and art hours, and the Lapse split.
  class SetReviewerFigures < AdminMcp::Tool
    writes "set_reviewer_figures", "Set a ship's AI, art and Lapse hours",
           "Sets the figures the review page's hours slider saves (Ships::AiCoding.set_reviewer_figures!): AI coding hours and art hours, with what looked " \
           "AI-generated, and optionally how much of the Lapse time counts and how much of it was coding. The limits change at once. Only a waiting ship that " \
           "is not your own. Answers { saved, limits }.",
           { ship_id: { type: "integer", description: "The ship ID." },
             ai_hours: { type: "number", minimum: 0, description: "AI coding hours." },
             art_hours: { type: "number", minimum: 0, description: "Art hours." },
             ai_reason: { type: "string", maxLength: AdminMcp::Tool::AUDIT_TEXT_MAX, description: "What looked AI-generated, in a line (when AI is above Hackatime's figure)." },
             lapse_hours: { type: "number", minimum: 0, description: "How much of the Lapse time counts. Left out: unchanged." },
             lapse_coding_hours: { type: "number", minimum: 0, description: "How much of the counted Lapse time was coding. Left out: unchanged." } },
           required: %w[ship_id ai_hours art_hours]

    def self.run(args, caller)
      ship = AdminMcp::Tools::Ships.visible.find(args[:ship_id])
      AdminMcp::Tools::Ships.open_for_review!(ship, caller)
      ActiveRecord::Base.transaction do
        saved = Ships::AiCoding.set_reviewer_figures!(ship, ai_hours: args[:ai_hours].to_s, art_hours: args[:art_hours].to_s, ai_reason: (text(args[:ai_reason], max: AdminMcp::Tool::AUDIT_TEXT_MAX) if args.key?(:ai_reason)),
                                                      lapse_hours: args.key?(:lapse_hours) ? args[:lapse_hours].to_s : :keep, lapse_coding_hours: args.key?(:lapse_coding_hours) ? args[:lapse_coding_hours].to_s : :keep)
        raise AdminMcp::Refused, "Not saved: #{ship.errors.full_messages.first || 'nothing changed'}." unless saved

        AdminAudit.record!(actor: caller.user, action: "ship_figures_set", subject: ship,
                           metadata: { ship_id: ship.id, reviewer_ai_hours: ship.reviewer_ai_hours&.to_s, reviewer_art_hours: ship.reviewer_art_hours&.to_s, reviewer_lapse_hours: ship.reviewer_lapse_hours&.to_s, reviewer_lapse_coding_hours: ship.reviewer_lapse_coding_hours&.to_s, reason: ship.reviewer_ai_reason.to_s })
      end
      answer(ship)
    end

    def self.answer(ship)
      limits = Ships::Limits.for(ship.reload)
      { saved: true, limits: { ai_coding: limits.ai_coding / 3600.0, art: limits.art / 3600.0, lapse: limits.lapse / 3600.0, lapse_coding: limits.lapse_coding / 3600.0,
                               most_to_approve: limits.most / 3600.0, cut: limits.cut?, over_a_third_ai: limits.over_third?, reason: limits.reason } }
    end
  end
end
