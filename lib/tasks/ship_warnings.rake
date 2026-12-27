require "json"
require "digest"
require "yaml"

namespace :ships do
  desc "Backtest the pre-ship warnings on every decided ship as it was when submitted (read only). ENV: IDS=1,2 ONLY=ai_share,double_dip CACHE_DIR=/tmp/bt FACTS=1"
  task backtest_warnings: :environment do
    cache_dir = ENV["CACHE_DIR"].presence&.then { |dir| FileUtils.mkdir_p(dir) && dir }
    cached = lambda do |namespace, live|
      lambda do |path|
        file = cache_dir && File.join(cache_dir, "#{namespace}-#{Digest::SHA1.hexdigest(path)}.json")
        if file && File.exist?(file)
          code, body = JSON.parse(File.read(file))
          next [ code, body ]
        end
        code, body = live.call(path)
        body = body.to_s.dup.force_encoding("UTF-8").scrub if body
        File.write(file, JSON.generate([ code, body ])) if file && [ 200, 404, 409 ].include?(code)
        [ code, body ]
      end
    end
    github = cached.call("gh", Github::Api.method(:get))
    gitea = cached.call("gt", ->(path) { Ships::Warnings::GiteaSource.new(owner: "x", name: "y", window_from: Time.current, as_of: Time.current).fetch(path) })
    cupid_fetch = ->(id) { Ships::Warnings::Cupid.fetch(id) }

    categories = YAML.load_file(Rails.root.join("test/data/warnings/sendback_categories.yml")).transform_values(&:to_a)
    reason_for = { "commit_cadence" => %w[commit_cadence], "ai_share" => %w[ai_over_third], "readme_content" => %w[readme_thin],
                   "playable_not_build" => %w[playable_not_a_build], "repo_no_project_files" => %w[repo_missing_project_files], "double_dip" => %w[double_dipping] }
    only = ENV["ONLY"].to_s.split(",").presence || Ships::Warnings.keys
    ships = Ship.where(status: %w[approved changes_needed rejected]).includes(:user).order(:id)
    ships = ships.where(id: ENV["IDS"].split(",")) if ENV["IDS"].present?

    rows = ships.map do |ship|
      # The Unified DB is read today, so records another program approved after this ship was sent are dropped: a check before Send could not have seen them.
      # (Cupid has no history: its answer is today's.)
      double_claim = lambda do
        verdict = UnifiedYsws::DoubleClaim.check(ship)
        next verdict unless verdict.respond_to?(:claims)

        seen = verdict.claims.reject { |claim| (at = claim.approved_at || claim.created_at) && Time.zone.parse(at.to_s) > ship.submitted_at }
        verdict.with(claims: seen)
      end
      context = Ships::Warnings::Context.from_ship(ship, as_of: ship.submitted_at, http: github, gitea_http: gitea, double_claim: double_claim, cupid: -> { Ships::Warnings::Cupid.lookup(ship.demo_url, ship.repo_url, fetch: cupid_fetch) })
      results = Ships::Warnings.call(context, only: only).index_by(&:key)
      puts "#{ship.id} #{ship.status} #{categories[ship.id].to_a.join('+')} #{results.values.map { |r| "#{r.key}=#{r.status}" }.join(' ')}" if ENV["FACTS"].in?(%w[1 2])
      puts "  #{results.values.map { |r| "#{r.key}: #{r.facts.to_json}" }.join("\n  ")}" if ENV["FACTS"] == "1"
      { id: ship.id, status: ship.status, cats: categories[ship.id].to_a, results: results }
    end

    puts "\nShips run: #{rows.size} (approved #{rows.count { |r| r[:status] == 'approved' }}, sent back #{rows.count { |r| r[:status] != 'approved' }})"
    puts format("%-24s %-22s %-18s %-14s %s", "detector", "sent back for it", "approved flagged", "other sendback", "unchecked (reason set / approved)")
    only.each do |key|
      reasons = reason_for[key]
      by_reason = rows.select { |r| (r[:cats] & reasons).any? }
      approved = rows.select { |r| r[:status] == "approved" && r[:cats].empty? }
      others = rows.select { |r| r[:status] != "approved" && (r[:cats] & reasons).empty? }
      state = ->(row) { row[:results][key].status }
      hit = by_reason.select { |r| state.(r) == :warn }
      miss = by_reason.select { |r| state.(r) != :warn }
      false_flags = approved.select { |r| state.(r) == :warn }
      other_flags = others.select { |r| state.(r) == :warn }
      puts format("%-24s %-22s %-18s %-14s %s", key, "#{hit.size}/#{by_reason.size}", "#{false_flags.size}/#{approved.size}", "#{other_flags.size}/#{others.size}",
                  "#{by_reason.count { |r| state.(r) == :unchecked }} / #{approved.count { |r| state.(r) == :unchecked }}")
      puts "    misses (sent back for it, not flagged): #{miss.map { |r| "#{r[:id]}#{'?' if state.(r) == :unchecked}" }.join(' ')}"
      puts "    false flags (approved, flagged):        #{false_flags.map { |r| r[:id] }.join(' ')}"
      puts "    flagged, sent back for another reason:  #{other_flags.map { |r| r[:id] }.join(' ')}"
    end
  end
end
