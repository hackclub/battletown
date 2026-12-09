module AdminMcp
  # For each check on the review page: which get_ship fields can answer it, and what only a look outside the MCP can (a browser on the playable link, a clone
  # of the code). get_ship puts this on every check as `evidence_available`, so a pre-review does not answer a check from data that does not cover it:
  # `coverage` "full" means the fields answer it, "partial" means they inform it but something is left to look at, "none" means they cannot answer it.
  module CheckEvidence
    Evidence = Struct.new(:coverage, :in_get_ship, :outside, keyword_init: true)

    BY_KEY = {
      "name" => Evidence.new(coverage: "full", in_get_ship: %w[player.display_name], outside: []),
      "screenshot" => Evidence.new(coverage: "partial", in_get_ship: %w[screenshots], outside: [ "look at the picture with get_ship_screenshot (the picture itself is not in get_ship)" ]),
      "new_shot" => Evidence.new(coverage: "partial", in_get_ship: %w[checklist.new_shot.auto_answer screenshots], outside: [ "compare the two pictures with get_ship_screenshot" ]),
      "readme" => Evidence.new(coverage: "full", in_get_ship: %w[repository.readme.text repository.readme.truncated repository.readme.error], outside: [ "running the project's instructions (only what the text says is known)" ]),
      "hackatime" => Evidence.new(coverage: "partial", in_get_ship: %w[hours.per_day hours.per_hackatime_project hackatime.spans hackatime.longest_span_hours hackatime.longest_gap_hours],
                                  outside: [ "per-file, per-language and per-branch Hackatime activity is not available (hackatime.per_file is unavailable), so whether time is on files that do not exist cannot be told here" ]),
      "lapse" => Evidence.new(coverage: "partial", in_get_ship: %w[lapse_recordings limits.lapse_recorded limits.lapse_coding], outside: [ "watching the recordings in a browser (their urls are in lapse_recordings)" ]),
      "demo" => Evidence.new(coverage: "none", in_get_ship: %w[submission.demo_url], outside: [ "open the playable link in a browser and try it; get_ship only has the address" ]),
      "demo_updated" => Evidence.new(coverage: "none", in_get_ship: %w[submission.demo_url submission.description], outside: [ "open the playable link in a browser and compare it with the described changes" ]),
      "time" => Evidence.new(coverage: "partial", in_get_ship: %w[hours submission.description repository.commits code_range.files limits], outside: [ "the code (a clone of the repository) to judge what the described hours built" ]),
      "ai" => Evidence.new(coverage: "partial", in_get_ship: %w[limits.ai_coding limits.hackatime_ai limits.over_a_third_ai], outside: [ "reading the code in a clone for AI-written parts (Hackatime's figure only counts AI tools it saw)" ]),
      "public_repo" => Evidence.new(coverage: "full", in_get_ship: %w[repository.status], outside: []),
      "timeline" => Evidence.new(coverage: "full", in_get_ship: %w[repository.commits repository.uncommitted_hours hackatime.spans], outside: []),
      "original" => Evidence.new(coverage: "partial", in_get_ship: %w[originality repository.ownership repository.info], outside: [ "comparing the code with another project (a clone and a look at the repository named in the flags)" ])
    }.freeze

    ASKED = Evidence.new(coverage: "none", in_get_ship: %w[submission.description repository.commits code_range], outside: [ "open the playable link and read the code (git diff code_range.base_sha..head_sha): whether the reviewer's request was done is not in get_ship" ])
    QUEST = Evidence.new(coverage: "none", in_get_ship: %w[quests code_range], outside: [ "the player's note is a claim: a quest counts only if git diff code_range.base_sha..head_sha ADDS what it asks (already there before base_sha does not count); check the code and the playable link" ])
    UNKNOWN = Evidence.new(coverage: "none", in_get_ship: [], outside: [ "no evidence mapping for this check: do not answer it from get_ship alone" ])

    module_function

    def for_key(key)
      found = BY_KEY[key] || (key.start_with?("asked_") ? ASKED : key.start_with?("quest_") ? QUEST : UNKNOWN)
      { coverage: found.coverage, in_get_ship: found.in_get_ship, outside_the_mcp: found.outside }
    end
  end
end
