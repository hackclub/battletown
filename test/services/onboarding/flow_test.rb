require "test_helper"

class Onboarding::FlowTest < ActiveSupport::TestCase
  Flow = Onboarding::Flow

  def answers_for(pace: nil, prize: "tshirt")
    session = { onb: {} }
    user = User.new(hca_uid: "flow", prize_key: prize, pace_minutes: pace)
    Onboarding::Answers.new(session, user)
  end

  test "every step has a unique key, a known kind, and phases never go backward" do
    assert_equal Flow::KEYS.uniq, Flow::KEYS
    assert Flow::STEPS.all? { |step| %i[choice multi info prize pledge system].include?(step.kind) }
    assert_equal Flow::STEPS.map(&:phase).sort, Flow::STEPS.map(&:phase)
    assert_equal User::ONBOARDING_STEPS, Flow.phase("celebrate")
  end

  test "every generic question step has words and options, and no two options share a value" do
    answers = answers_for
    Flow::STEPS.select { |step| %i[choice multi].include?(step.kind) && !OnboardingsController::OWN_PAGE.include?(step.key) }.each do |step|
      question = Onboarding::Questions.for(step.key, answers)
      assert question, step.key
      assert question.title.present?, step.key
      values = question.options.map { |option| option[:value] }
      assert_operator values.size, :>=, 2, step.key
      assert_equal values.uniq, values, step.key
    end
  end

  test "the screens tell one story in this order" do
    assert_equal %w[age prize schedule signup account found celebrate], Flow.visible(answers_for(prize: "mechanical_keyboard")).map(&:key)
  end

  test "next and previous step between the screens in both directions" do
    answers = answers_for
    assert_equal "prize", Flow.next_key("age", answers)
    assert_equal "schedule", Flow.next_key("prize", answers)
    assert_equal "signup", Flow.next_key("schedule", answers)
    assert_equal "schedule", Flow.previous_key("signup", answers)
  end

  test "the screens that were taken out are gone" do
    assert_empty Flow::KEYS & %w[made support coding_when stops stops_answer]
  end

  test "a signed-in person never sees the age or the pledge" do
    keys = Flow.visible(answers_for, signed_in: true).map(&:key)
    assert_not_includes keys, "age"
    assert_not_includes keys, "signup"
  end

  test "progress counts only the screens this person will see" do
    answers = answers_for
    position, total = Flow.progress("schedule", answers)
    assert_equal Flow.visible(answers).size, total
    assert_equal 3, position
  end
end
