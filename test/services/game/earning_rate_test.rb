require "test_helper"

# Game::EarningRate: the one sum behind the dashboard's earning line. The base comes from game.yml, the boosts ADD (never multiply), a boost
# whose flag is off is left out, and a boost still locked today is kept apart so the page can say what would raise the rate.
class Game::EarningRateTest < ActiveSupport::TestCase
  Crew = Struct.new(:in_crew, :size, :unlock) do
    def in_crew? = in_crew
    def unlocked? = unlock
  end

  setup { @user = users(:onboarded) }

  def rate(streak_bps: 0, streak_active: false, crew: nil)
    Game::EarningRate.for(@user, streak_bps: streak_bps, streak_active: streak_active, crew: crew)
  end

  # Quests::Bonus ships on another branch. Stands one in for the block (or, once it exists, swaps its percent_for), and puts things back.
  def quest_bonus(percent)
    existed = defined?(Quests::Bonus)
    original = Quests::Bonus.method(:percent_for) if existed && Quests::Bonus.respond_to?(:percent_for)
    if existed
      Quests::Bonus.define_singleton_method(:percent_for) { |_user, **| percent }
    else
      Quests.const_set(:Bonus, Module.new { define_singleton_method(:percent_for) { |_user, **| percent } })
    end
    yield
  ensure
    if !existed
      Quests.send(:remove_const, :Bonus)
    elsif original
      Quests::Bonus.define_singleton_method(:percent_for, original)
    end
  end

  test "a new player earns the base, with the first streak step still locked" do
    result = rate(streak_bps: Game::BonusRamp.bps(1))
    assert_equal Game::Config.current.coins_per_hour, result.base
    assert_equal 10, result.coins_per_hour
    assert_equal 0, result.active_bps
    assert result.raisable?
    assert_equal 11, result.potential_coins_per_hour # 5% of 10 is 0.5, a half rounds up
  end

  test "day 0, day 1 and day 14 or more of the streak" do
    assert_equal 10, rate(streak_bps: Game::BonusRamp.bps(0), streak_active: true).coins_per_hour
    assert_equal 11, rate(streak_bps: Game::BonusRamp.bps(1), streak_active: true).coins_per_hour
    day14 = rate(streak_bps: Game::BonusRamp.bps(14), streak_active: true)
    assert_equal 2000, day14.active_bps
    assert_equal 12, day14.coins_per_hour
    assert_equal day14.coins_per_hour, rate(streak_bps: Game::BonusRamp.bps(40), streak_active: true).coins_per_hour
  end

  test "streak and crew add: 20% plus 5% is 25% of the base, not 1.2 times 1.05" do
    crew = Crew.new(true, 2, true)
    with_feature(:team) do
      result = rate(streak_bps: 2000, streak_active: true, crew: crew)
      assert_equal 2500, result.active_bps
      assert_equal 13, result.coins_per_hour # 12.5, a half rounds up
      assert_equal %i[streak crew], result.active_parts.map(&:key)
    end
  end

  test "a crew with nobody else coded yet is kept as a locked part, and adds nothing" do
    crew = Crew.new(true, 3, false)
    result = rate(streak_bps: 2000, streak_active: true, crew: crew)
    assert_equal 2000, result.active_bps
    assert_equal 2500, result.potential_bps
    assert_equal false, result.part(:crew).active
    assert result.raisable?
  end

  test "no crew, or a crew of one, leaves the crew out entirely" do
    assert_nil rate(streak_bps: 500, crew: Crew.new(false, 0, false)).part(:crew)
    assert_nil rate(streak_bps: 500, crew: Crew.new(true, 1, false)).part(:crew)
    assert_nil rate(streak_bps: 500).part(:crew)
  end

  test "the crew percent is read from game.yml" do
    bps = Teams::Config.current.bonus_bps
    assert_equal bps, rate(crew: Crew.new(true, 2, true)).part(:crew).bps
  end

  test "quests are left out while the flag is off or the quest bonus does not exist, and added when both hold" do
    assert_nil rate.part(:quest), "no Quests::Bonus on this branch, or flag off"
    quest_bonus(30) do
      without_feature(:quests) { assert_nil rate.part(:quest) }
      with_feature(:quests) do
        result = rate(streak_bps: 2000, streak_active: true, crew: Crew.new(true, 2, true))
        assert_equal 3000, result.part(:quest).bps
        assert_equal 5500, result.active_bps
        assert_equal 16, result.coins_per_hour # 10 x 1.55 = 15.5 rounds up
      end
    end
  end

  test "a tiered quest percent (the hard tier, 45) reads as +45% quests and adds to the rest" do
    quest_bonus(45) do
      with_feature(:quests) do
        result = rate(streak_bps: 500, streak_active: true)
        assert_equal 4500, result.part(:quest).bps
        assert_equal "+45% quests", "+#{Dashboard::Presenter.percent_text(result.part(:quest).bps)} quests"
        assert_equal 15, result.coins_per_hour # 50% of 10
      end
    end
  end

  test "all three with quests, none of them unlocked: only the base counts" do
    quest_bonus(0) do
      with_feature(:quests) do
        result = rate(streak_bps: 500, crew: Crew.new(true, 2, false))
        assert_equal 10, result.coins_per_hour
        assert_equal false, result.part(:quest).active
      end
    end
  end
end
