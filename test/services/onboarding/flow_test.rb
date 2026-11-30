require "test_helper"

class Onboarding::FlowTest < ActiveSupport::TestCase
  Flow = Onboarding::Flow

  def answers_for(made: "some", stops: [], pace: nil, prize: "tshirt")
    session = { onb: { "made" => made, "stops" => stops } }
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

  def counts(made: "some", stops: %w[time])
    list = Flow.visible(answers_for(made: made, stops: stops))
    [ list.count(&:question), list.count { |step| step.kind == :info } ]
  end

  test "question and info screens per branch" do
    assert_equal [ 6, 1 ], counts, "made some: no support screen, one obstacle answer"
    assert_equal [ 5, 1 ], counts(made: "never"), "never made: the support screen shows, no stops screens"
  end

  test "the screens tell one story in this order" do
    some = Flow.visible(answers_for(made: "some", stops: %w[time], prize: "mechanical_keyboard")).map(&:key)
    assert_equal %w[age prize made coding_when schedule stops stops_answer signup account found celebrate], some
    never = Flow.visible(answers_for(made: "never", prize: "mechanical_keyboard")).map(&:key)
    assert_equal %w[age prize made support coding_when schedule signup account found celebrate], never
    little = Flow.visible(answers_for(made: "little", stops: %w[none])).map(&:key)
    assert_equal %w[age prize made support coding_when schedule stops signup account found celebrate], little
  end

  test "next and previous skip hidden screens in both directions" do
    never = answers_for(made: "never")
    assert_equal "support", Flow.next_key("made", never)
    assert_equal "signup", Flow.next_key("schedule", never)
    assert_equal "schedule", Flow.previous_key("signup", never)
    some = answers_for(made: "some")
    assert_equal "coding_when", Flow.next_key("made", some)
    assert_equal "prize", Flow.next_key("age", some, signed_in: false)
  end

  test "a signed-in person never sees the age or the pledge" do
    keys = Flow.visible(answers_for, signed_in: true).map(&:key)
    assert_not_includes keys, "age"
    assert_not_includes keys, "signup"
  end

  test "progress counts only the screens this person will see" do
    answers = answers_for(made: "never")
    position, total = Flow.progress("support", answers)
    assert_equal Flow.visible(answers).size, total
    assert_equal Flow.visible(answers).map(&:key).index("support") + 1, position
  end
end
