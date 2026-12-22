require "test_helper"

# Fakes for the pre-ship warning tests: GitHub's answers, a double-claim verdict, and a cache that remembers (the test environment's is a null store).
module PreshipWarningsSupport
  REPO_URL = "https://github.com/octo/space-farm".freeze

  def fake_github(files: %w[main.py scenes/farm.py], readme: "Space Farm is a farming game. " * 8, commits: [], calls: nil)
    lambda do |path|
      calls << path if calls
      if path.include?("/readme") then [ 200, { "encoding" => "base64", "content" => Base64.strict_encode64(readme), "html_url" => "https://github.com/octo/space-farm/blob/main/README.markdown" }.to_json ]
      elsif path.include?("/git/trees/") then [ 200, { "truncated" => false, "tree" => files.map { |file| { "type" => "blob", "path" => file } } }.to_json ]
      elsif path.include?("per_page=100") then [ 200, commits.map { |at| { "sha" => SecureRandom.hex(4), "commit" => { "committer" => { "date" => at.utc.iso8601 }, "message" => "work" } } }.to_json ]
      elsif path.include?("/commits") then [ 200, [ { "sha" => "abc123" } ].to_json ]
      elsif path.include?("/releases") then [ 200, "[]" ]
      else [ 404, "{}" ]
      end
    end
  end

  def down_github = ->(_path) { [ nil, nil ] }

  # A verdict with one record from another program. `kinds` is how it is tied ("code_url", "playable_url" or "person_project"), `approved_at` its approval date (nil: not approved yet).
  def verdict(possible: true, programs: [ "Terra" ], kinds: [ "code_url" ], approved_at: "2026-12-01")
    claim = UnifiedYsws::DoubleClaim::Claim.new(record_id: "rec1", programs: programs, approved_at: approved_at, created_at: nil, hours: 3.0, kinds: kinds, ties: [ "same code URL" ],
                                               phrases: [ "the same code URL" ], possible: possible, same_person: true)
    UnifiedYsws::DoubleClaim::Verdict.new(status: :checked, claims: [ claim ], recent: 0, reason: nil)
  end

  def use_memory_cache
    @was_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  def reset_preship
    Rails.cache = @was_cache if @was_cache
    Ships::Warnings::Live.http = Ships::Warnings::Live.double_claim = Ships::Warnings::Live.cupid = nil
  end
end
