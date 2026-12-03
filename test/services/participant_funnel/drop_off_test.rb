require "test_helper"

# ParticipantFunnel::DropOff: the step-by-step onboarding drop-off over insights.events. Each journey is a visit (before sign-up) or the person it
# became, counted once per step; rates use each step's own viewers; small cells are "<5" for a period and never for all time.
class ParticipantFunnelDropOffTest < ActiveSupport::TestCase
  T0 = Time.utc(2026, 11, 20, 12)

  setup do
    @original = ENV.values_at("ADMIN_HCA_UIDS", "ANALYTICS_EXCLUDE_HCA_UIDS")
    ENV.delete("ADMIN_HCA_UIDS")
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS")
    User.update_all(analytics_excluded: true) # the fixture users stay out of every count
    @n = 0
  end

  teardown do
    ENV["ADMIN_HCA_UIDS"] = @original.first
    ENV["ANALYTICS_EXCLUDE_HCA_UIDS"] = @original.last
    ENV.delete("ADMIN_HCA_UIDS") if @original.first.nil?
    ENV.delete("ANALYTICS_EXCLUDE_HCA_UIDS") if @original.last.nil?
  end

  # --- builders -----------------------------------------------------------------------------------------------------------------------

  def viewed(step) = [ "onboarding_step_viewed", { "step" => step } ]
  def done(step) = [ "onboarding_step_completed", { "step" => step } ]

  # One anonymous visit with these events (name or [name, props]) at `at`.
  def visit(*events, at: T0, user: nil)
    @n += 1
    record = AnalyticsVisit.create!(visit_key: "dropoff-#{SecureRandom.hex(6)}", started_at: at, user: user)
    events.each_with_index do |event, index|
      name, props = event.is_a?(Array) ? event : [ event, {} ]
      AnalyticsEvent.create!(name: name, props: props, occurred_at: at + index.seconds, visit: record, user: user)
    end
    record
  end

  def person(uid = "ident!od#{SecureRandom.hex(4)}") = User.create!(hca_uid: uid, display_name: "Person #{uid}")

  # The same visit before and after sign-up: its events carry the account once the person signs in (Analytics::Visitor#link!).
  def signed_up_visit(*events, at: T0)
    user = person
    visit(*events, at: at, user: user)
    user
  end

  def row(result, key) = result.fetch(:rows).find { |candidate| candidate[:key] == key } || flunk("no #{key} row")

  def steps(result) = result.fetch(:rows).reject { |candidate| candidate[:divider] }.map { |candidate| candidate[:key] }

  def drop_off(**options) = ParticipantFunnel::DropOff.run(**options)

  # --- the table follows the flow -------------------------------------------------------------------------------------------------------

  test "every screen of Onboarding::Flow has a row in flow order, a label, and every step of the flow is a known analytics step" do
    assert_equal Onboarding::Flow::KEYS, ParticipantFunnel::DropOff.keys
    assert_equal Onboarding::Flow::KEYS, ParticipantFunnel::DropOff::LABELS.keys, "a screen added to the flow needs a label here"
    flow_rows = steps(drop_off).select { |key| Onboarding::Flow::KEYS.include?(key) }
    assert_equal Onboarding::Flow::KEYS, flow_rows, "a screen added to the flow needs a row, in order"
    assert((ParticipantFunnel::DropOff::COMPLETED_BY.keys + ParticipantFunnel::DropOff::CONDITIONAL.keys).all? { |key| Onboarding::Flow::KEYS.include?(key) })
    allowed = YAML.load_file(Rails.root.join("config/analytics.yml"), aliases: true).dig("shared", "buckets", "onboarding_step")
    assert_empty Onboarding::Flow::KEYS - allowed.map(&:to_s), "every flow step must be allowed as an onboarding_step event property"
  end

  test "blocks: the sign-up divider splits visits before from people after, the exit follows age, and the finish and the player funnel close the table" do
    result = drop_off
    rows = result.fetch(:rows)
    dividers = rows.select { |candidate| candidate[:divider] }
    assert_equal [ "before_signup", "after_signup", "finished", "player_funnel" ], dividers.map { |divider| divider[:block] }
    assert_match(/Before sign-up.*browser visit/, dividers.first[:step])
    assert_match(/After sign-up.*one person/, dividers[1][:step])
    keys = rows.map { |candidate| candidate[:key] }
    assert_equal "ineligible", keys[keys.index("age") + 1]
    assert_equal "divider", keys[keys.index("signup") + 1], "the sign-up divider comes right after the sign-up screen"
    assert_equal [ "Onboarded", "Linked Hackatime", "First active day" ], rows.select { |candidate| candidate[:block] == "player_funnel" && !candidate[:divider] }.map { |candidate| candidate[:step] }
  end

  # --- counts and rates ---------------------------------------------------------------------------------------------------------------

  test "viewed, completed, completion rate, drop-off, cumulative retention and change from the step before, for a whole flow of visits" do
    10.times { visit(viewed("age")) }                                                                       # 10 saw age
    8.times { visit(viewed("age"), done("age"), viewed("prize")) }                                           # 8 passed, 8 saw prize
    6.times { visit(viewed("age"), done("age"), viewed("prize"), done("prize"), viewed("made")) }            # 6 passed prize
    result = drop_off
    age = row(result, "age")
    assert_equal [ 24, 14, 10 ], age.values_at(:viewed, :completed, :dropped)
    assert_equal [ 58.3, 41.7, 100.0, nil ], age.values_at(:completed_percent, :dropped_percent, :retention_percent, :change_percent)
    prize = row(result, "prize")
    assert_equal [ 14, 6, 8, 42.9, 57.1 ], prize.values_at(:viewed, :completed, :dropped, :completed_percent, :dropped_percent)
    assert_equal [ 58.3, -41.7 ], prize.values_at(:retention_percent, :change_percent)
    made = row(result, "made")
    assert_equal [ 6, 0, 6, 0.0 ], made.values_at(:viewed, :completed, :dropped, :completed_percent)
    assert_equal [ 25.0, -57.1 ], made.values_at(:retention_percent, :change_percent)
    assert_equal 0, row(result, "schedule")[:viewed]
    assert_nil row(result, "schedule")[:completed_percent], "no viewers, no rate, no division by zero"
  end

  test "repeat views and repeat completions of a step by the same visit count once" do
    visit(viewed("age"), viewed("age"), viewed("age"), done("age"), done("age"))
    age = row(drop_off, "age")
    assert_equal [ 1, 1, 0 ], age.values_at(:viewed, :completed, :dropped)
  end

  test "a completed step with no view event counts as viewed, so a rate never passes 100 percent" do
    visit(done("prize"))
    prize = row(drop_off, "prize")
    assert_equal [ 1, 1, 0, 100.0 ], prize.values_at(:viewed, :completed, :dropped, :completed_percent)
  end

  test "a conditional step is read from its own viewers, not the step before, and its change from the step before is left blank" do
    4.times { visit(viewed("made"), done("made"), viewed("support"), done("support"), viewed("coding_when")) }  # said little: saw support
    6.times { visit(viewed("made"), done("made"), viewed("coding_when")) }                                     # skipped it
    2.times { visit(viewed("made"), done("made"), viewed("support")) }                                         # saw it and left
    result = drop_off
    support = row(result, "support")
    assert_equal [ 6, 4, 2, 66.7, 33.3 ], support.values_at(:viewed, :completed, :dropped, :completed_percent, :dropped_percent)
    assert_nil support[:change_percent]
    assert_match(/little or nothing/, support[:about])
    # The step after it is compared with the last step everyone is shown (made), not with support.
    assert_equal [ 10, -16.7 ], [ row(result, "coding_when")[:viewed], row(result, "coding_when")[:change_percent] ]
    assert_equal 12, row(result, "made")[:viewed]
  end

  test "a visit that skipped a conditional step is not a drop-off at it" do
    visit(viewed("made"), done("made"), viewed("coding_when"), done("coding_when"))
    result = drop_off
    assert_equal [ 0, 0, 0 ], row(result, "stops_answer").values_at(:viewed, :completed, :dropped)
    assert_equal [ 1, 1 ], row(result, "coding_when").values_at(:viewed, :completed)
  end

  test "the ineligible exit counts visits that said they are not a teen, as part of the age drop-off" do
    3.times { visit(viewed("age"), "onboarding_ineligible") }
    2.times { visit(viewed("age"), done("age")) }
    result = drop_off
    exit_row = row(result, "ineligible")
    assert_equal [ 3, 60.0 ], exit_row.values_at(:dropped, :dropped_percent)
    assert_nil exit_row[:viewed]
    assert_equal [ 5, 2, 3 ], row(result, "age").values_at(:viewed, :completed, :dropped)
  end

  # --- one continuous journey across sign-up ----------------------------------------------------------------------------------------------

  test "a person who signs up is counted once at every step, before and after sign-up, through the visit that carries their account" do
    signed_up_visit(viewed("age"), done("age"), viewed("signup"), "signed_up", viewed("account"), [ "hackatime_linked", { "from" => "onboarding" } ],
                    viewed("found"), done("found"), viewed("celebrate"), "onboarding_completed")
    visit(viewed("age"), done("age"), viewed("signup")) # a visit that did not sign up
    result = drop_off
    assert_equal [ 2, 2, 0 ], row(result, "age").values_at(:viewed, :completed, :dropped)
    assert_equal [ 2, 1, 1 ], row(result, "signup").values_at(:viewed, :completed, :dropped), "getting past sign-up is signed_up"
    assert_equal [ 1, 1, 0 ], row(result, "account").values_at(:viewed, :completed, :dropped)
    assert_equal [ 1, 1, 0 ], row(result, "found").values_at(:viewed, :completed, :dropped)
    assert_equal [ 1, 1 ], row(result, "celebrate").values_at(:viewed, :completed)
    finished = row(result, "finished")
    assert_equal [ 1, 50.0 ], finished.values_at(:completed, :retention_percent)
  end

  test "events of a person in later visits join the same journey, and the account screen counts a link made on the way as reached and done" do
    user = signed_up_visit(viewed("age"), done("age"), viewed("signup"), "signed_up")
    visit(viewed("account"), [ "hackatime_linked", { "from" => "onboarding" } ], at: T0 + 1.hour, user: user)
    visit(viewed("celebrate"), "onboarding_completed", at: T0 + 2.hours, user: user)
    result = drop_off
    assert_equal [ 1, 1, 1, 1 ], [ row(result, "age")[:viewed], row(result, "signup")[:completed], row(result, "account")[:completed], row(result, "celebrate")[:completed] ]
    assert_equal 1, result[:units], "one person, however many visits"
  end

  test "a Hackatime link made outside onboarding is not a way past the account step" do
    visit(viewed("account"), [ "hackatime_linked", { "from" => "settings" } ])
    assert_equal [ 1, 0, 1 ], row(drop_off, "account").values_at(:viewed, :completed, :dropped)
  end

  test "a screen that fires no completed event is read from the event that marks getting past it" do
    assert_equal({ "signup" => "name = 'signed_up'", "celebrate" => "name = 'onboarding_completed'" }, ParticipantFunnel::DropOff::COMPLETED_BY.slice("signup", "celebrate"))
    visit(viewed("celebrate"))
    assert_equal [ 1, 0, 1 ], row(drop_off, "celebrate").values_at(:viewed, :completed, :dropped)
  end

  # --- period, rank, small cells ---------------------------------------------------------------------------------------------------------

  test "the period keeps the visits whose first event falls in it, follows them to the end, and the window's own days are inclusive" do
    visit(viewed("age"), done("age"), at: Time.utc(2026, 11, 1, 9))                      # before
    visit(viewed("age"), done("age"), at: Time.utc(2026, 11, 11, 4, 59))                # last minute of the first day (23:59 EST)
    visit(viewed("age"), done("age"), at: Time.utc(2026, 11, 11, 5))                    # after the end (00:00 EST on the 11th)
    started = visit(viewed("age"), at: Time.utc(2026, 11, 10, 8))
    AnalyticsEvent.create!(name: "onboarding_step_completed", props: { "step" => "age" }, occurred_at: Time.utc(2026, 11, 13), visit: started) # finishes after the period
    all = drop_off
    assert_equal 4, row(all, "age")[:viewed]
    assert_not all[:filtered]
    window = drop_off(since: Date.new(2026, 11, 10), until: Date.new(2026, 11, 10))
    assert window[:filtered]
    assert_equal "<5", row(window, "age")[:viewed], "two visits in a period are hidden"
    assert_equal 2, window[:units]
    wide = drop_off(since: Date.new(2026, 11, 1), until: Date.new(2026, 11, 30))
    assert_equal [ "<5", 4 ], [ row(wide, "age")[:viewed], wide[:units] ]
  end

  test "in a period a count of one to four is <5 and takes the rates that would give it away; all time is never hidden" do
    5.times { visit(viewed("age"), done("age"), viewed("prize")) }
    3.times { visit(viewed("age"), done("age"), viewed("prize")) }
    2.times { visit(viewed("age"), viewed("prize"), done("prize")) }
    period = drop_off(since: Date.new(2026, 11, 1), until: Date.new(2026, 11, 30))
    age = row(period, "age")
    assert_equal [ 10, 8, "<5" ], age.values_at(:viewed, :completed, :dropped)
    assert_nil age[:completed_percent]
    assert_nil age[:dropped_percent]
    assert_equal 100.0, age[:retention_percent]
    prize = row(period, "prize")
    assert_equal [ 10, "<5", 8 ], prize.values_at(:viewed, :completed, :dropped)
    assert_nil prize[:completed_percent]
    all = row(drop_off, "prize")
    assert_equal [ 10, 2, 8, 20.0, 80.0 ], all.values_at(:viewed, :completed, :dropped, :completed_percent, :dropped_percent), "all time is the real numbers"
  end

  test "the three steps that lose the most people carry the badges, and a step losing fewer than five is never one" do
    stops = [ [ "age" ], [ "age", "prize" ], [ "age", "prize", "made" ], [ "age", "prize", "made", "coding_when" ], [ "age", "prize", "made", "coding_when", "schedule" ] ]
    { 0 => 9, 1 => 5, 2 => 7, 3 => 6, 4 => 4 }.each do |depth, people|
      people.times do
        passed = stops.last.first(depth)
        visit(*passed.flat_map { |step| [ viewed(step), done(step) ] }, viewed(stops.last[depth]))
      end
    end
    result = drop_off
    assert_equal({ "age" => 9, "prize" => 5, "made" => 7, "coding_when" => 6, "schedule" => 4 }, %w[age prize made coding_when schedule].to_h { |key| [ key, row(result, key)[:dropped] ] })
    flags = result[:rows].filter_map { |candidate| [ candidate[:key], candidate[:flag] ] if candidate[:flag] }.to_h
    assert_equal({ "age" => "drop_1", "made" => "drop_2", "coding_when" => "drop_3" }, flags)
    assert_nil row(result, "prize")[:flag], "the fourth is not a headline"
    assert_nil row(result, "schedule")[:flag], "four people lost is not a headline"
  end

  # --- exclusion, empty, privacy ---------------------------------------------------------------------------------------------------------

  test "staff, simulated players and listed testers move no number" do
    included = person("ident!od-measured")
    staff = person("ident!od-staff")
    tester = person("ident!od-tester")
    [ staff, tester ].each { |excluded| excluded.update_columns(analytics_excluded: true) }
    sim = person("sim!od")
    visit(viewed("age"), done("age"), user: included)
    [ staff, tester, sim ].each { |excluded| visit(viewed("age"), done("age"), "signed_up", "onboarding_completed", user: excluded) }
    result = drop_off
    assert_equal [ 1, 1 ], row(result, "age").values_at(:viewed, :completed)
    assert_equal 0, row(result, "finished")[:completed]
    assert_equal 1, result[:units]
  end

  test "with no events at all every step is zero, no rate divides by zero, and there is no first event date" do
    result = drop_off
    assert_nil result[:first_event_at]
    assert_equal 0, result[:units]
    flow = result[:rows].select { |candidate| Onboarding::Flow::KEYS.include?(candidate[:key]) }
    assert_equal Onboarding::Flow::KEYS.size, flow.size
    assert(flow.all? { |candidate| candidate.values_at(:viewed, :completed, :dropped) == [ 0, 0, 0 ] })
    assert(flow.all? { |candidate| candidate.values_at(:completed_percent, :dropped_percent, :retention_percent, :change_percent, :flag).all?(&:nil?) })
    assert_equal 0, row(result, "finished")[:completed]
    assert_nil row(result, "finished")[:retention_percent]
  end

  test "the coverage date is the first step event recorded" do
    visit(viewed("age"), at: Time.utc(2026, 11, 22, 9))
    visit(done("age"), at: Time.utc(2026, 11, 21, 18, 30))
    assert_equal Time.utc(2026, 11, 21, 18, 30), drop_off[:first_event_at]
  end

  test "the tail is the participant funnel's own numbers, with the share of the people who signed up" do
    signed = Array.new(6) { |index| User.create!(hca_uid: "ident!od-tail#{index}", created_at: T0) }
    signed.first(5).each { |user| user.update_columns(onboarded_at: T0 + 1.hour, onboarding_step: 6) }
    result = drop_off
    onboarded = row(result, "onboarded")
    assert_equal 5, onboarded[:completed]
    assert_equal "83.3% of the 6 people who signed up.", onboarded[:about]
    assert_equal ParticipantFunnel.run[:ever_reached].find { |step| step[:key] == :linked_hackatime }[:count], row(result, "linked_hackatime")[:completed]
    period = drop_off(since: Date.new(2026, 11, 20), until: Date.new(2026, 11, 20))
    assert_equal 5, row(period, "onboarded")[:completed]
    assert_equal "<5", row(period, "first_active_day")[:completed], "a period hides a small cell, as the participant funnel does"
    assert_equal 0, row(result, "first_active_day")[:completed]
  end

  test "nothing about a person is in a row: only the keys of the table, numbers and words" do
    user = signed_up_visit(viewed("age"), "signed_up")
    result = drop_off
    expected = %i[block key step viewed completed completed_percent dropped dropped_percent retention_percent change_percent flag about divider]
    assert(result[:rows].all? { |candidate| (candidate.keys - expected).empty? })
    text = result.to_s
    [ user.hca_uid, user.display_name, user.analytics_id ].each { |personal| assert_not_includes text, personal.to_s }
  end
end
