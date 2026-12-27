require "application_system_test_case"
require_relative "../support/ships_test_support"

# The per-recording Lapse paint on the admin review page (lapse_paint_controller.js) leaves no gaps. At 8x a paint key or a speed change used to throw away the
# stretch played since the last timeupdate, leaving thin unwatched, unpainted slivers ("Watched 96%, painted 96%"). Real 8x playback in headless Chrome is flaky,
# so these tests mount the real controller on the real review page, then give its video a fake clock and fake properties (duration, currentTime, paused,
# ended, playbackRate) and fire the media events themselves, one timeupdate per quarter second of wall time (two seconds of video at 8x).
class LapsePaintGapsTest < ApplicationSystemTestCase
  include ShipsTestSupport

  LENGTH = 9180 # real tracked seconds of the recording
  DURATION = 153 # seconds of video: 60 real seconds per second of video
  ACTIVITY = { repo: "public", source: "github", info: {}, readme: 1234, all_authors: false, others_commits: 0, commits: [], spans: [],
               from: Time.utc(2026, 11, 7).to_f, to: Time.utc(2026, 11, 8).to_f, uncommitted: 0 }.freeze
  PAINT = "window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.lapse-paint'), 'lapse-paint')".freeze

  # The fake clock and fake video, and the helpers that drive them. `wall` is performance.now in milliseconds, kept in step with video time by `step`.
  DRIVER = <<~JS.freeze
    window.drive = (() => {
      const paint = #{PAINT}
      const video = paint.video
      const state = { duration: #{DURATION}, currentTime: 0, paused: true, ended: false, playbackRate: 1, readyState: 4 }
      Object.keys(state).forEach((name) => Object.defineProperty(video, name, { get: () => state[name], set: (value) => { state[name] = value }, configurable: true }))
      let wall = 1000
      performance.now = () => wall
      // The fake video presents pictures like a real one: a requestVideoFrameCallback the test answers with a picture of the playhead's time (mediaTime = currentTime).
      let callback = null
      video.requestVideoFrameCallback = (cb) => { callback = cb; return 1 }
      paint.watchFrames()
      const frame = () => { const cb = callback; callback = null; if (cb) cb(wall, { mediaTime: state.currentTime }) }
      const fire = (name) => video.dispatchEvent(new Event(name))
      const press = (key) => document.dispatchEvent(new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true }))
      const KEYS = { art: "1", code: "2", off: "3", none: "0" }
      const drive = {
        paint, video, state, fire, press,
        // The real-seconds position of the playhead.
        at: () => state.currentTime / state.duration * #{LENGTH},
        frame,
        play: () => { state.paused = false; fire("play"); frame() },
        // Plays `seconds` of video at the current speed: the wall clock moves with it, then one timeupdate.
        step: (seconds) => { wall += seconds / state.playbackRate * 1000; state.currentTime = Math.min(state.currentTime + seconds, state.duration); frame(); fire("timeupdate") },
        // The same without the timeupdate: time passes between two ticks (the pictures keep coming).
        advance: (seconds) => { wall += seconds / state.playbackRate * 1000; state.currentTime = Math.min(state.currentTime + seconds, state.duration); frame() },
        steps: (count, seconds) => { for (let i = 0; i < count; i++) drive.step(seconds) },
        // Switches the paint by key or by clicking its chip.
        switchTo: (how, kind) => { if (how === "key") press(KEYS[kind]); else paint.legend.querySelector('[data-paint="' + kind + '"]').click() },
        // Playing reached the end: the last timeupdate, then pause, then ended (the media spec's order).
        finish: () => { state.currentTime = state.duration; frame(); fire("timeupdate"); state.paused = true; fire("pause"); state.ended = true; fire("ended") },
        // Puts the paint in a given state (segments, seen, afk), paused at `media` seconds of video, the paint switched off.
        load: (segments, seen, afk, media) => {
          drive.reset(); paint.segments = segments; paint.seen = seen; paint.afk = afk; paint.draw()
          state.currentTime = media; fire("seeking"); fire("seeked"); drive.frame()
          fire("pointerdown") // the player was clicked: its keys are live
        },
        reset: () => { paint.segments = []; paint.seen = []; paint.paint = null; paint.lastT = null; paint.playedTo = null; state.currentTime = 0; state.paused = true; state.ended = false },
        // One run of switches: `how` is "key" or "chip", `mode` "playing" or "paused" (switching before play), `rate` 1 or 8. Every switch is noted with the playhead.
        run: (how, mode, rate) => {
          drive.reset()
          paint.setSpeed(rate)
          const tick = 0.25 * rate // video seconds per timeupdate
          const marks = []
          const sw = (kind) => { drive.switchTo(how, kind); marks.push([kind, drive.at()]) }
          if (mode === "paused") {
            state.currentTime = 10; fire("seeking"); fire("seeked"); drive.frame()
            marks.push(["art", 0]) // the first color fills every hole from 0 up to the playhead at once (even paused)
            sw("art"); sw("code") // two switches while paused, no tick between
            drive.play()
          } else {
            drive.play()
            sw("art")
          }
          const start = drive.at()
          drive.steps(3, tick)
          drive.advance(0.7 * tick); sw("code") // between two ticks
          drive.advance(0.3 * tick); sw("off"); sw("art") // two in a row with no tick between
          drive.advance(0.4 * tick); sw("code"); drive.advance(0.15 * tick); sw("none") // with a fraction of a tick between
          drive.steps(2, tick); sw("off")
          drive.steps(2, tick)
          return { marks, start, end: drive.at(), segments: paint.segments, seen: paint.seen }
        }
      }
      return drive
    })()
  JS

  setup do
    OmniAuth.config.test_mode = true
    @original_env = ENV["ADMIN_HCA_UIDS"]
    @admin = users(:onboarded)
    @teen = users(:new_user)
    @teen.update_columns(display_name: "Casey Teen", created_at: Time.utc(2026, 11, 1, 12), signed_up_on: Date.new(2026, 11, 1), onboarded_at: Time.utc(2026, 11, 2), onboarding_step: 4)
    project = make_project(@teen, name: "Freefall")
    code(@teen, Date.new(2026, 11, 7), 10_332)
    @ship = submit_ship(project)
    @ship.update_columns(art_seconds: LENGTH, lapse_seconds: LENGTH, ai_coding_seconds: 0)
    ENV["ADMIN_HCA_UIDS"] = @admin.hca_uid
    OmniAuth.config.mock_auth[:hack_club] = OmniAuth::AuthHash.new(provider: "hack_club", uid: @admin.hca_uid, extra: { raw_info: {} })
    visit root_path
    page.execute_script(<<~JS)
      const form = document.createElement("form")
      form.method = "post"
      form.action = "/auth/hack_club"
      const token = document.createElement("input")
      token.type = "hidden"
      token.name = "authenticity_token"
      token.value = document.querySelector("meta[name=csrf-token]")?.content || ""
      form.append(token)
      document.body.append(form)
      form.submit()
    JS
    assert_current_path dashboard_path
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:hack_club] = nil
    @original_env.nil? ? ENV.delete("ADMIN_HCA_UIDS") : ENV["ADMIN_HCA_UIDS"] = @original_env
  end

  # The review page with one stubbed Lapse recording (the stubs are the sources the activity request reads), the paint controller mounted, the fake video in.
  # `saved` is a row already saved for it; `saved_at` backdates that row.
  def with_recording(saved: { segments: [], seen: [] }, saved_at: nil)
    row = { id: "tl1", name: "Freefall", at: Time.utc(2026, 11, 7, 14).to_f, duration: DURATION.to_f, tracked: LENGTH, length: LENGTH,
            url: "https://lapse.hackclub.com/timelapse/tl1", playback_url: "https://127.0.0.1:9/none.mp4" }
    ShipLapseSplit.create!({ ship: @ship, timelapse_id: "tl1", length_seconds: LENGTH, afk: [] }.merge(saved))
    ShipLapseSplit.where(ship: @ship).update_all(updated_at: saved_at) if saved_at
    stub_method(Ships::RepoActivity, :call, ->(*) { ACTIVITY }) do
      stub_method(Lapse, :timelapses, ->(*, **) { Lapse::Result.new([ row ], true) }) do
        visit admin_ship_path(@ship)
        assert_selector ".lapse-paint video", visible: :all
        wait_until("the paint controller never connected") { page.evaluate_script("Boolean(window.Stimulus && #{PAINT} && #{PAINT}.video)") }
        page.execute_script(DRIVER)
        yield
      end
    end
  end

  def split = ShipLapseSplit.find_by!(ship: @ship, timelapse_id: "tl1")

  def assert_touching(segments, message = nil)
    assert_equal 0, segments.first[0], message
    segments.each_cons(2) { |a, b| assert_in_delta a[1], b[0], 0.01, "#{message}: #{a.inspect} then #{b.inspect} leave a gap" }
    assert_in_delta LENGTH, segments.last[1], 0.01, message
  end

  # What the switches should have painted: each color from the playhead where it was switched on to where the next switch came. "none" paints nothing while it
  # plays, but the next color picked fills that unpainted stretch (holes are filled up to the playhead), so a "none" takes the color of the next real switch.
  def expected_segments(marks, end_at)
    out = []
    marks = marks.each_with_index.map { |(kind, at), index| [ kind == "none" ? marks.drop(index + 1).map(&:first).find { |k| k != "none" } || "none" : kind, at ] }
    marks.each_with_index do |(kind, at), index|
      finish = index + 1 < marks.size ? marks[index + 1][1] : end_at
      next if kind == "none" || finish - at < 0.01

      if out.last && out.last[2] == kind && (out.last[1] - at).abs < 0.01 then out.last[1] = finish else out << [ at, finish, kind ] end
    end
    out
  end

  test "keys, speed changes and the end of the video leave no unpainted or unwatched stretch" do
    with_recording do
      presses = page.evaluate_script(<<~JS)
        (() => {
          const d = window.drive
          const marks = []
          const key = (name) => { d.press(name); marks.push([name, d.at()]) }
          d.paint.setSpeed(8)
          d.play()
          key("1") // at 0, before the first tick
          d.steps(3, 2)
          d.advance(0.7); key("2") // between two ticks
          d.steps(3, 2)
          d.advance(1.3); key("3")
          d.steps(2, 2)
          d.advance(0.4); d.paint.setSpeed(1) // 8x to 1x mid-tick
          d.steps(3, 1)
          d.advance(0.5); d.paint.setSpeed(8) // and back
          d.advance(1.1); key("1")
          while (d.state.currentTime < d.state.duration - 2.9) d.step(2)
          d.advance(d.state.duration - 0.8 - d.state.currentTime) // stops short of the end, no tick
          d.finish()
          return marks
        })()
      JS
      state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, complete: #{PAINT}.isComplete(), status: #{PAINT}.status.textContent })")

      segments = state["segments"]
      assert_touching segments, "painted segments"
      assert_equal %w[art code off art], segments.map(&:last)
      # Each key's color starts exactly where the playhead was when it was pressed: the stretch since the last tick was painted the old color first.
      presses.drop(1).each_with_index { |(_key, at), index| assert_in_delta at, segments[index + 1][0], 0.01, "key #{index + 2} began away from the playhead" }
      assert_equal 1, state["seen"].size, "what was watched has a gap: #{state['seen']}"
      assert_in_delta 0, state["seen"][0][0], 0.01
      assert_in_delta LENGTH, state["seen"][0][1], 0.01
      assert state["complete"], "the recording should be complete"
      assert_equal "Watched and painted: done.", state["status"]

      wait_until("the finished recording was never saved") { split.complete? }
      assert_touching split.segments, "saved segments"
      assert_equal [ [ 0, LENGTH ] ], split.seen
    end
  end

  # Every way of switching (keys 1/2/3/0 and the chips), playing and paused, at 1x and 8x, alone and in quick succession: one stretch ends exactly where the
  # next begins, and what was watched is one stretch.
  test "every way of switching the paint ends one stretch where the next begins" do
    with_recording do
      %w[key chip].product(%w[playing paused], [ 1, 8 ]).each do |how, mode, rate|
        label = "#{how}, #{mode}, #{rate}x"
        result = page.evaluate_script("window.drive.run(#{how.to_json}, #{mode.to_json}, #{rate})")
        expected = expected_segments(result["marks"], result["end"])
        actual = result["segments"]
        assert_equal expected.map(&:last), actual.map(&:last), "#{label}: kinds #{actual.inspect}"
        expected.zip(actual).each do |want, got|
          assert_in_delta want[0], got[0], 0.01, "#{label}: a stretch started away from where its switch was made: #{actual.inspect}"
          assert_in_delta want[1], got[1], 0.01, "#{label}: a stretch ended away from where the next switch was made: #{actual.inspect}"
        end
        assert_equal 1, result["seen"].size, "#{label}: watched has a gap: #{result['seen']}"
        assert_in_delta result["start"], result["seen"][0][0], 0.01, label
        assert_in_delta result["end"], result["seen"][0][1], 0.01, label
      end
    end
  end

  # Pausing between two ticks counts the stretch played since the last tick; switching while paused and playing on leaves no sliver at the pause point.
  test "pausing between ticks leaves no sliver, and switching while paused then playing on stays gap-free" do
    with_recording do
      [ 1, 8 ].each do |rate|
        result = page.evaluate_script(<<~JS)
          (() => {
            const d = window.drive
            d.reset()
            d.paint.setSpeed(#{rate})
            const tick = 0.25 * #{rate}
            d.play(); d.press("1")
            d.steps(3, tick)
            d.advance(0.7 * tick)
            d.state.paused = true; d.fire("pause") // between two ticks
            const first = d.at()
            const seenAtPause = JSON.parse(JSON.stringify(d.paint.seen))
            d.press("2") // switched while paused
            d.state.paused = false; d.fire("play")
            d.steps(3, tick)
            return { first, seenAtPause, seen: d.paint.seen, segments: d.paint.segments, end: d.at() }
          })()
        JS
        assert_equal 1, result["seenAtPause"].size, "#{rate}x: #{result['seenAtPause']}"
        assert_in_delta result["first"], result["seenAtPause"][0][1], 0.01, "#{rate}x: the stretch to the pause point was not counted"
        assert_in_delta result["end"], result["seen"][0][1], 0.01, "#{rate}x: playing on did not extend what was watched"
        assert_equal 1, result["seen"].size, "#{rate}x: watched has a gap after playing on: #{result['seen']}"
        assert_equal %w[art code], result["segments"].map(&:last)
        assert_in_delta result["first"], result["segments"][0][1], 0.01, "#{rate}x"
        assert_in_delta result["first"], result["segments"][1][0], 0.01, "#{rate}x: the color after the pause does not start where the last ended"
        assert_in_delta result["end"], result["segments"][1][1], 0.01, "#{rate}x"
      end
    end
  end

  # Armand's fill-the-holes rule (2026-12-21): picking 1, 2 or 3 paints every unpainted stretch from 0 to the playhead at once, never repainting a painted or AFK
  # stretch, playing, paused or after a seek. Painting is not watching: what was watched only grows by playing.
  test "skipping to the end and picking a color paints all of it but does not count it as watched" do
    with_recording do
      page.execute_script("const d = window.drive; d.state.currentTime = d.state.duration; d.fire('seeking'); d.fire('seeked'); d.frame(); d.fire('pointerdown'); d.press('1')")
      state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, complete: #{PAINT}.isComplete(), status: #{PAINT}.status.textContent })")
      assert_equal [ [ 0, LENGTH, "art" ] ], state["segments"]
      assert_empty state["seen"], "painting is not watching"
      refute state["complete"]
      assert_equal "Watched 0%, painted 100%. Watch it to the end.", state["status"]
      wait_until("the painted recording was never saved", wait: 8) { split.segments.present? }
      assert_equal [ [ 0, LENGTH, "art" ] ], split.segments
      assert_empty split.seen
      refute split.complete?
    end
  end

  %w[key chip].each do |how|
    test "picking a color by #{how} fills only the holes up to the playhead and leaves painted and AFK stretches alone" do
      old = { segments: [ [ 600, 1200, "code" ], [ 2400, 3000, "off" ] ], seen: [ [ 0, 5000 ] ], afk: [ [ 3600, 4200 ] ] }
      with_recording(saved: old) do
        page.execute_script("const d = window.drive; d.load([[600,1200,'code'],[2400,3000,'off']], [[0,5000]], [[3600,4200]], 80); d.switchTo(#{how.to_json}, 'off')") # playhead at 4800
        state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, afk: #{PAINT}.afk })")
        kind_at = ->(second) { state["segments"].find { |a, b, _| a <= second && second < b }&.last }
        assert_equal "off", kind_at.call(300), "the hole before the first stretch"
        assert_equal "code", kind_at.call(900), "a painted stretch keeps its color"
        assert_equal "off", kind_at.call(1800), "the hole between"
        assert_equal "off", kind_at.call(2700)
        assert_equal "off", kind_at.call(3300), "the hole before the AFK stretch"
        assert_nil kind_at.call(3900), "the AFK stretch is not painted over"
        assert_equal "off", kind_at.call(4500), "the hole after the AFK stretch, up to the playhead"
        assert_nil kind_at.call(4900), "nothing past the playhead changes"
        assert_in_delta 4800, state["segments"].map { |_, b, _| b }.max, 0.5
        assert_equal [ [ 600, 1200, "code" ] ], state["segments"].select { |_, _, kind| kind == "code" }
        assert_equal [ [ 0, 5000 ] ], state["seen"]
        assert_equal [ [ 3600, 4200 ] ], state["afk"]
      end
    end
  end

  test "the status says whether watching or painting is left, and never 100 while something is missing" do
    with_recording do
      status = lambda do |segments, seen|
        page.evaluate_script("(() => { const p = #{PAINT}; p.segments = #{segments.to_json}; p.seen = #{seen.to_json}; p.afk = []; p.draw(); return p.status.textContent })()")
      end
      pct = ->(seconds) { (seconds * 100.0 / LENGTH).round }
      assert_equal "Not watched yet.", status.call([], [])
      assert_equal "Watched 0%, painted 100%. Watch it to the end.", status.call([ [ 0, LENGTH, "art" ] ], [])
      assert_equal "Watched 100%, painted 0%. Paint every stretch.", status.call([], [ [ 0, LENGTH ] ])
      assert_equal "Watched #{pct.call(4000)}%, painted #{pct.call(2000)}%. Watch to the end and paint every stretch.", status.call([ [ 0, 2000, "art" ] ], [ [ 0, 4000 ] ])
      assert_equal "Watched 99%, painted 100%. Watch it to the end.", status.call([ [ 0, LENGTH, "art" ] ], [ [ 0, LENGTH - 10 ] ])
      assert_equal "Watched 100%, painted 99%. Paint every stretch.", status.call([ [ 0, LENGTH - 10, "art" ] ], [ [ 0, LENGTH ] ])
      assert_equal "Watched and painted: done.", status.call([ [ 0, LENGTH, "art" ] ], [ [ 0, LENGTH ] ])
    end
  end

  test "an arrow-key skip is left unwatched and unpainted" do
    with_recording do
      page.execute_script(<<~JS)
        const d = window.drive
        d.paint.setSpeed(8)
        d.play()
        d.press("1")
        d.steps(10, 2)
        d.press("ArrowRight") // +5 s of video: 300 real seconds
        d.fire("seeking"); d.fire("seeked"); d.frame()
        d.steps(10, 2)
        d.state.paused = true; d.fire("pause") // stops partway: the rest of the video is not played
      JS
      state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, complete: #{PAINT}.isComplete(), status: #{PAINT}.status.textContent })")
      skipped_from = 20 * 60.0 # 10 ticks of 2 s of video, 60 real seconds each
      assert_equal 2, state["seen"].size, "the skipped stretch must split what was watched: #{state['seen']}"
      assert_in_delta skipped_from, state["seen"][0][1], 0.01
      assert_in_delta skipped_from + 300, state["seen"][1][0], 0.01
      assert_in_delta skipped_from, state["segments"][0][1], 0.01
      assert_in_delta skipped_from + 300, state["segments"][1][0], 0.01
      refute state["complete"]
      refute_equal "Watched and painted: done.", state["status"]
    end
  end

  test "a recording saved before the fix with slivers between watched stretches heals on load and saves" do
    old = { segments: [ [ 0, 1000, "art" ], [ 1120, 5000, "code" ], [ 5120, LENGTH, "off" ] ], seen: [ [ 0, 1000 ], [ 1120, 5000 ], [ 5120, LENGTH ] ] }
    with_recording(saved: old, saved_at: Time.utc(2026, 12, 20, 12)) do
      page.execute_script("window.drive.fire('loadedmetadata')")
      state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, complete: #{PAINT}.isComplete() })")
      assert_equal [ [ 0, LENGTH ] ], state["seen"]
      assert_touching state["segments"], "healed segments"
      kind_at = ->(second) { state["segments"].find { |a, b, _| a <= second && second < b }.last }
      assert_equal "art", kind_at.call(1060), "the first sliver takes the color before it"
      assert_equal "code", kind_at.call(5060), "the second sliver takes the color before it"
      assert state["complete"]
      wait_until("the healed recording was never saved") { split.seen == [ [ 0, LENGTH ] ] }
      assert_touching split.segments, "saved healed segments"
    end
  end

  test "a gap of 300 real seconds in an old recording is a skip and stays" do
    old = { segments: [ [ 0, 3000, "art" ], [ 3300, LENGTH, "code" ] ], seen: [ [ 0, 3000 ], [ 3300, LENGTH ] ] }
    with_recording(saved: old, saved_at: Time.utc(2026, 12, 20, 12)) do
      page.execute_script("window.drive.fire('loadedmetadata')")
      state = page.evaluate_script("({ segments: #{PAINT}.segments, seen: #{PAINT}.seen, complete: #{PAINT}.isComplete() })")
      assert_equal [ [ 0, 3000 ], [ 3300, LENGTH ] ], state["seen"]
      assert_equal [ [ 0, 3000, "art" ], [ 3300, LENGTH, "code" ] ], state["segments"]
      refute state["complete"]
      assert_equal [ [ 0, 3000 ], [ 3300, LENGTH ] ], split.seen, "nothing was saved for an unhealed row"
    end
  end
end
