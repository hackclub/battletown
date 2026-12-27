require "test_helper"
require_relative "../../support/ships_test_support"
require_relative "../../support/fraudy_helper"

# Ships::FraudCheck: Fraudy's answer per ship and Hackatime project, kept in the cache. The client is a fake; nothing reaches the network.
class Ships::FraudCheckTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ShipsTestSupport
  include FraudyHelper

  setup do
    @user = connect_hackatime(users(:onboarded))
    other = make_project(@user, name: "Website", hackatime: "website")
    @project = make_project(@user)
    (7..9).each { |day| code(@user, Date.new(2026, 11, day), HOUR); code(@user, Date.new(2026, 11, day), HOUR, hackatime: "website") }
    @ship = submit_ship(@project)
    @ship.update_columns(hackatime_projects: %w[space-farm website])
    clear_enqueued_jobs
    other
  end

  NO_LOOKUP = ->(_) { nil }

  def key_for(project) = Ships::FraudCheck.cache_key(@ship.reload, "4321", project)

  test "inert with the flag off or with no token: nothing is cached, enqueued or asked" do
    without_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      Ships::FraudCheck.run(@ship, client: (client = FakeClient.new(scored)), lookup: NO_LOOKUP)
      assert_empty client.calls
    end
    assert_no_enqueued_jobs
    assert_nil Rails.cache.read(key_for("space-farm"))
    with_feature(:fraud_check) do
      ENV.delete("FRAUDY_TOKEN")
      Ships::FraudCheck.request(@ship)
      Ships::FraudCheck.run(@ship, client: (client = FakeClient.new(scored)), lookup: NO_LOOKUP)
      assert_empty client.calls
      assert_not Ships::FraudCheck.enabled?
    end
    assert_no_enqueued_jobs
  end

  test "request marks every project pending and enqueues the job once" do
    with_feature(:fraud_check) do
      assert_enqueued_jobs 1, only: FraudCheckJob do
        Ships::FraudCheck.request(@ship)
      end
      assert_equal %w[pending pending], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
      assert_equal %w[space-farm website], Ships::FraudCheck.status(@ship).map { |row| row[:project] }
    end
  end

  test "a request when everything already has an entry enqueues nothing, and force asks again for all" do
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      Ships::FraudCheck.run(@ship, client: FakeClient.new(scored), lookup: NO_LOOKUP)
      clear_enqueued_jobs
      Ships::FraudCheck.request(@ship)
      assert_no_enqueued_jobs
      assert_equal %w[scored scored], Ships::FraudCheck.status(@ship).map { |row| row[:state] }

      assert_enqueued_jobs 1, only: FraudCheckJob do
        Ships::FraudCheck.request(@ship, force: true)
      end
      assert_equal %w[pending pending], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
    end
  end

  test "only the projects with no entry are marked, and a request with no Hackatime id or no projects does nothing" do
    with_feature(:fraud_check) do
      Rails.cache.write(key_for("website"), scored.to_cache, expires_in: 1.hour)
      Ships::FraudCheck.request(@ship)
      assert_equal %w[pending scored], Ships::FraudCheck.status(@ship).map { |row| row[:state] }

      clear_enqueued_jobs
      @ship.update_columns(hackatime_projects: [])
      Ships::FraudCheck.request(@ship, force: true)
      assert_no_enqueued_jobs
      @ship.update_columns(hackatime_projects: %w[space-farm])
      @user.hackatime_connection.destroy
      Ships::FraudCheck.request(@ship.reload, force: true)
      assert_no_enqueued_jobs
      assert_equal [ "unavailable" ], Ships::FraudCheck.status(@ship.reload).map { |row| row[:state] }
    end
  end

  test "a repository that is blank or not on GitHub is never asked about: no_repo at read time, nothing cached or enqueued" do
    with_feature(:fraud_check) do
      [ "https://gitlab.com/octo/space-farm", "" ].each do |repo|
        @ship.update_columns(snapshot_edits: { "repo_url" => repo }) # the database refuses a blank link on the ship itself; a reviewer's edit may blank it
        Ships::FraudCheck.request(@ship.reload, force: true)
        Ships::FraudCheck.run(@ship, client: (client = FakeClient.new(scored)), lookup: NO_LOOKUP)
        assert_empty client.calls
        assert_no_enqueued_jobs
        rows = Ships::FraudCheck.status(@ship)
        assert_equal %w[no_repo no_repo], rows.map { |row| row[:state] }
        assert_equal "The code isn't on GitHub, so Fraudy can't check.", rows.first[:message]
      end
    end
  end

  test "request never raises, even when the cache breaks" do
    with_feature(:fraud_check) do
      stub_method(Rails.cache, :write, ->(*) { raise "cache down" }) { assert_nil Ships::FraudCheck.request(@ship) }
    end
  end

  test "run asks Fraudy for each project with the id, the exact name and the repository, and writes each result" do
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(scored(prediction: "definitely"), scored(prediction: "most_likely_not", human: 3600, ai: 0, total: 3600))
      Ships::FraudCheck.run(@ship, client: client, lookup: NO_LOOKUP)
      assert_equal [ [ "4321", "space-farm", REPO ], [ "4321", "website", REPO ] ], client.calls.map { |call| call.values_at(:hackatime_id, :project, :github_repo) }
      rows = Ships::FraudCheck.status(@ship)
      assert_equal %w[definitely most_likely_not], rows.map { |row| row[:prediction] }
      assert_equal [ [ "Definitely fraud", "destructive" ], [ "Most likely not fraud", "success" ] ], rows.map { |row| row.values_at(:label, :variant) }
      assert_equal [ "10 h", "3 h", "8.67 h" ], rows.first.values_at(:human_text, :ai_text, :total_text)
      assert_equal [ "10h", "3h", "8.67h" ], rows.first.values_at(:human_short, :ai_short, :total_short)
      assert_equal "https://fraudy.hackclub.com/?u=4321&project=space-farm", rows.first[:url]
    end
  end

  test "run sends GitHub's own spelling of the repository when the lookup finds it, and the stored link when it does not" do
    with_feature(:fraud_check) do
      @ship.update_columns(snapshot_edits: { "repo_url" => "https://github.com/octo/space-farm" })
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(scored)
      asked = []
      Ships::FraudCheck.run(@ship, client: client, lookup: ->(path) { asked << path; "Octo/Space-Farm" })
      assert_equal [ "https://github.com/Octo/Space-Farm" ] * 2, client.calls.pluck(:github_repo)
      assert_equal [ "octo/space-farm" ], asked, "one lookup for the whole run"

      Rails.cache.clear
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(scored)
      Ships::FraudCheck.run(@ship, client: client, lookup: NO_LOOKUP)
      assert_equal [ "https://github.com/octo/space-farm" ] * 2, client.calls.pluck(:github_repo)

      Rails.cache.clear
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(scored)
      Ships::FraudCheck.run(@ship, client: client, lookup: ->(_) { "someone/else" })
      assert_equal [ "https://github.com/octo/space-farm" ] * 2, client.calls.pluck(:github_repo), "a different repository is never sent"
      Ships::FraudCheck.run(@ship, client: client, lookup: ->(_) { raise "boom" })
    end
  end

  test "the four tiers and a null prediction read as their words and badge variants" do
    with_feature(:fraud_check) do
      { "suspicious" => [ "Suspicious", "warning" ], "maybe" => [ "Maybe fraud", "info" ], nil => [ "No verdict", "muted" ] }.each do |prediction, expected|
        Rails.cache.clear
        @ship.update_columns(hackatime_projects: %w[space-farm])
        Ships::FraudCheck.request(@ship)
        Ships::FraudCheck.run(@ship, client: FakeClient.new(scored(prediction: prediction)), lookup: NO_LOOKUP)
        assert_equal expected, Ships::FraudCheck.status(@ship).first.values_at(:label, :variant)
      end
    end
  end

  test "one project failing never stops the others, and a client that raises is an error row" do
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      client = FakeClient.new(->(**) { raise "boom" }, scored)
      Ships::FraudCheck.run(@ship, client: client, lookup: NO_LOOKUP)
      rows = Ships::FraudCheck.status(@ship)
      assert_equal %w[error scored], rows.map { |row| row[:state] }
      assert_equal Fraudy::Client::BUSY, rows.first[:message]
    end
  end

  test "run skips a project that already has a result, and no_heartbeats is kept as a result" do
    with_feature(:fraud_check) do
      Rails.cache.write(key_for("space-farm"), scored.to_cache, expires_in: 1.hour)
      Ships::FraudCheck.request(@ship)
      empty = Fraudy::Result.new(state: "no_heartbeats", prediction: nil, human_seconds: 0, ai_seconds: 0, recommended_deflation_seconds: nil, recommended_total_seconds: nil, code: nil, message: nil)
      client = FakeClient.new(empty)
      Ships::FraudCheck.run(@ship, client: client, lookup: NO_LOOKUP)
      assert_equal [ "website" ], client.calls.map { |call| call[:project] }
      assert_equal %w[scored no_heartbeats], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
    end
  end

  test "an error that may mend itself is kept two minutes, one that will not is kept twelve hours, a result twelve hours, a pending entry fifteen minutes" do
    with_feature(:fraud_check) do
      busy = Fraudy::Result.error("unavailable", Fraudy::Client::BUSY)
      stuck = Fraudy::Result.error("repo_mismatch", "Different repository.")
      travel_to Time.utc(2026, 11, 10, 12) do
        @ship.update_columns(hackatime_projects: %w[space-farm])
        Ships::FraudCheck.request(@ship)
        travel 14.minutes
        assert_equal [ "pending" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
        travel 2.minutes
        assert_equal [ "none" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }, "a job lost to a restart is asked for again"

        Ships::FraudCheck.request(@ship)
        Ships::FraudCheck.run(@ship, client: FakeClient.new(busy), lookup: NO_LOOKUP)
        travel 1.minute
        assert_equal [ "error" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
        travel 90.seconds
        assert_equal [ "none" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }, "the next look retries"

        Ships::FraudCheck.request(@ship)
        Ships::FraudCheck.run(@ship, client: FakeClient.new(stuck), lookup: NO_LOOKUP)
        travel 11.hours
        assert_equal [ "error" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
        travel 2.hours
        assert_equal [ "none" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }

        Ships::FraudCheck.request(@ship)
        Ships::FraudCheck.run(@ship, client: FakeClient.new(scored), lookup: NO_LOOKUP)
        travel 11.hours
        assert_equal [ "scored" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
        travel 2.hours
        assert_equal [ "none" ], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
      end
    end
  end

  test "an edited repository link is a new check, and the key holds no name or email" do
    with_feature(:fraud_check) do
      before = key_for("space-farm")
      @ship.update_columns(snapshot_edits: { "repo_url" => "https://github.com/octo/other" })
      assert_not_equal before, key_for("space-farm")
      assert_match(%r{\Aship_fraud_check/v2/ship-#{@ship.id}/\h{16}\z}, key_for("space-farm"))
    end
  end

  test "the cached entry and the rows hold no token" do
    with_feature(:fraud_check) do
      Ships::FraudCheck.request(@ship)
      Ships::FraudCheck.run(@ship, client: FakeClient.new(scored), lookup: NO_LOOKUP)
      assert_not_includes Ships::FraudCheck.status(@ship).to_json, FraudyHelper::TOKEN
      assert_not_includes Rails.cache.read(key_for("space-farm")).to_json, FraudyHelper::TOKEN
    end
  end

  test "status reads only: nothing is cached or enqueued by looking" do
    with_feature(:fraud_check) do
      assert_equal %w[none none], Ships::FraudCheck.status(@ship).map { |row| row[:state] }
      assert_no_enqueued_jobs
      assert_nil Rails.cache.read(key_for("space-farm"))
    end
  end

  test "the figures in a project's pill have no space, two decimals at most and no trailing zero" do
    assert_equal [ "4h", "1.5h", "4.33h", "0h", "0.25h", nil ], [ 14_400, 5_400, 15_600, 0, 900, nil ].map { |seconds| Ships::FraudCheck.short_hours(seconds) }
  end
end
