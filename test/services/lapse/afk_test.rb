require "test_helper"

# Telescreen's idle-stretch routine, ported: a run of unchanged frames spanning more than a minute of the real recording, at least two frames long.
class Lapse::AfkTest < ActiveSupport::TestCase
  def samples(changes, step: 30)
    changes.each_with_index.map { |changed, index| { at: index * step.to_f, changed: changed } }
  end

  test "a long run of unchanged frames is an idle stretch" do
    # Frames every 30 s: the last change is at 60 s, then idle until 210 s.
    found = Lapse::Afk.find(samples([ false, true, true, false, false, false, false, false, true, true ]))
    assert_equal [ [ 60, 210 ] ], found
  end

  test "a short pause is not idle" do
    assert_empty Lapse::Afk.find(samples([ false, true, false, false, true, true ]))
  end

  test "one idle frame is not enough, and nothing is found in a recording under a minute" do
    assert_empty Lapse::Afk.find([ { at: 0.0, changed: false }, { at: 100.0, changed: true }, { at: 200.0, changed: true } ])
    assert_empty Lapse::Afk.find(samples([ false, false, false ], step: 10), recording_seconds: 30)
  end

  test "the stretch running to the end of the recording counts" do
    assert_equal [ [ 30, 300 ] ], Lapse::Afk.find(samples([ false, true, false, false, false, false, false, false, false, false, false ]))
  end

  test "no video, no ffmpeg, no answer" do
    assert_nil Lapse::Afk.intervals("not a url", 600)
    assert_nil Lapse::Afk.intervals("https://cdn.example/x.mp4", 600, command: "/nonexistent/ffmpeg")
  end
end
