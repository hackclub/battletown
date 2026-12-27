require "application_system_test_case"
require_relative "../support/ships_test_support"

# The per-recording Lapse paint on the admin review page (lapse_paint_controller.js) when the video's picture freezes. WebKit (Safari) can keep currentTime and the
# clock running while it presents no new picture (found in Playwright WebKit on a real Lapse recording: a seek to the time it already has during playback does it,
# at 1x to 8x). The marker and what counts as watched or painted must follow the pictures really presented. Like the gaps test, this mounts the real controller on the
# real review page and gives its video a fake clock, fake properties and a fake requestVideoFrameCallback, and fires the media events and the pictures itself.
class LapsePaintFreezeTest < ApplicationSystemTestCase
  include ShipsTestSupport

  LENGTH = 9180 # real tracked seconds of the recording
  DURATION = 153 # seconds of video: 60 real seconds per second of video
  ACTIVITY = { repo: "public", source: "github", info: {}, readme: 1234, all_authors: false, others_commits: 0, commits: [], spans: [],
               from: Time.utc(2026, 11, 7).to_f, to: Time.utc(2026, 11, 8).to_f, uncommitted: 0 }.freeze
  PAINT = "window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.lapse-paint'), 'lapse-paint')".freeze

  # The fake clock, the fake video and its pictures. `wall` is performance.now in milliseconds. `shownMedia` is the video time of the last picture presented.
  # A seek (setting currentTime) is logged in `seeks`; with `applySeeks` off it does nothing, as when a recovery does not help yet.
  DRIVER = <<~JS.freeze
    window.drive = (() => {
      const paint = #{PAINT}
      const video = paint.video
      const state = { duration: #{DURATION}, currentTime: 0, paused: true, ended: false, playbackRate: 1, readyState: 4 }
      const seeks = []
      const fire = (name) => video.dispatchEvent(new Event(name))
      const drive = { paint, video, state, seeks, applySeeks: false, cb: null }
      Object.keys(state).forEach((name) => Object.defineProperty(video, name, { get: () => state[name], set: (value) => {
        if (name === "currentTime") {
          seeks.push(value)
          if (!drive.applySeeks) return
          state.currentTime = value
          fire("seeking"); fire("seeked")
        } else state[name] = value
      }, configurable: true }))
      let wall = 1000
      performance.now = () => wall
      video.requestVideoFrameCallback = (cb) => { drive.cb = cb; return 1 }
      paint.watchFrames()
      Object.assign(drive, {
        at: () => state.currentTime / state.duration * #{LENGTH},
        real: (media) => media / state.duration * #{LENGTH},
        play: () => { state.paused = false; fire("play") },
        // Plays `seconds` of video at the current speed: the wall clock moves with it, then one timeupdate.
        step: (seconds) => { wall += seconds / state.playbackRate * 1000; state.currentTime = Math.min(state.currentTime + seconds, state.duration); fire("timeupdate") },
        // The video presents a picture of video time `media` (the callback re-arms itself, as the real one does).
        frame: (media) => { const cb = drive.cb; drive.cb = null; drive.shownMedia = media; cb(wall, { mediaTime: media }) },
        // Plays `count` steps of `seconds`, each ending with a picture a little behind the playhead (what a decoder does at speed).
        playWith: (count, seconds, lag) => { for (let i = 0; i < count; i++) { drive.step(seconds); drive.frame(Math.max(state.currentTime - lag, 0)) } },
        // Plays `count` steps of `seconds` with no picture presented.
        freeze: (count, seconds) => { for (let i = 0; i < count; i++) drive.step(seconds) },
        covered: (list) => list.reduce((sum, [a, b]) => sum + (b - a), 0),
        snapshot: () => ({ seen: paint.seen.map((r) => [...r]), segments: paint.segments.map((r) => [...r]), head: parseFloat(paint.head.style.left) / 100 * #{LENGTH}, stalled: paint.stalled, ct: state.currentTime })
      })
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

  def split = ShipLapseSplit.find_by!(ship: @ship, timelapse_id: "tl1")

  test "a frozen picture counts nothing as watched or painted and the marker stays on the picture" do
    with_recording do
      out = page.evaluate_script(<<~JS)
        (() => {
          const d = window.drive
          d.paint.setSpeed(8)
          d.play()
          d.paint.setPaint("art")
          d.playWith(6, 2, 0.5) // six quarter seconds of wall time, a picture each
          const before = d.snapshot()
          const shownReal = d.real(d.shownMedia)
          d.freeze(8, 2) // two seconds of wall time at 8x: the clock runs 16 seconds of video, no picture comes
          const during = d.snapshot()
          const ahead = d.at()
          d.step(2); d.frame(d.state.currentTime - 0.5) // the pictures come back
          const resumeReal = d.real(d.shownMedia)
          d.playWith(3, 2, 0.5)
          const after = d.snapshot()
          return { before, during, after, shownReal, ahead, resumeReal }
        })()
      JS
      before, during, after = out.values_at("before", "during", "after")
      assert_operator out["ahead"] - out["shownReal"], :>, 800, "the test's clock should have run well ahead of the picture"
      # The marker sits on the last picture presented, a little behind the playhead, not on the playhead.
      assert_in_delta out["shownReal"], during["head"], 1
      assert during["stalled"], "two seconds with no picture is a freeze"
      # Nothing was counted while it was frozen (watched or painted), apart from what the pictures had shown.
      assert_operator during["seen"].last[1], :<=, out["shownReal"] + 1
      assert_operator during["segments"].last[1], :<=, out["shownReal"] + 1
      # Up to the last picture it was counted (before the freeze was found, the stretch to that picture was still counted), and no further.
      assert_in_delta out["shownReal"], during["seen"].last[1], 1
      assert_in_delta out["shownReal"], during["segments"].last[1], 1
      assert_operator during["seen"].last[1], :>, before["seen"].last[1] - 1
      # After the pictures come back counting restarts at the picture: the stretch that ran by while frozen is a gap, in what was watched and in the paint.
      assert_not after["stalled"]
      assert_operator after["seen"].size, :>=, 2, "the frozen stretch should be left unwatched: #{after['seen']}"
      assert_operator after["seen"][1][0], :>=, out["resumeReal"] - 1, "counting restarted away from the first picture: #{after['seen']}"
      assert_operator after["segments"].last[0], :>=, out["resumeReal"] - 1
      assert_operator after["seen"].last[1], :<=, after["head"] + 1, "what was counted ran ahead of the marker"
    end
  end

  test "a freeze is answered by seeking to another frame, back before the last picture first, then ahead" do
    with_recording do
      out = page.evaluate_script(<<~JS)
        (() => {
          const d = window.drive
          d.applySeeks = true
          d.paint.setSpeed(8)
          d.play()
          d.paint.setPaint("code")
          d.playWith(6, 2, 0.5)
          const shown = d.shownMedia
          const count = d.seeks.length
          d.freeze(6, 2) // the picture stops; 1.5 s of wall time is past the limit
          const first = d.seeks.slice(count)
          d.freeze(14, 2) // another 3.5 s
          const later = d.seeks.slice(count + first.length)
          d.playWith(3, 2, 0.5)
          return { shown, first, later, stalled: d.paint.stalled, snapshot: d.snapshot() }
        })()
      JS
      assert_equal 1, out["first"].size, "one seek when the freeze is found: #{out['first']}"
      assert_in_delta out["shown"] - 0.25, out["first"][0], 0.01, "the first seek goes back to just before the last picture"
      assert_operator out["later"].size, :>=, 1, "it seeks again while the freeze lasts"
      assert_operator out["later"][0], :>, out["first"][0]
      assert_not out["stalled"]
      # Once pictures flow again it is counted again, from where it is shown.
      assert_operator out["snapshot"]["seen"].last[1], :>, out["shown"] / DURATION * LENGTH
    end
  end

  test "a seek to the frame it is already on is not made while it plays" do
    with_recording do
      out = page.evaluate_script(<<~JS)
        (() => {
          const d = window.drive
          d.applySeeks = true
          d.paint.setSpeed(8)
          d.state.currentTime = 40
          d.play()
          const n = d.seeks.length
          d.paint.seekTo(40) // the same time
          d.paint.seekTo(40.05) // within a frame
          d.paint.seekBy(0)
          const same = d.seeks.length - n
          d.paint.seekTo(60)
          const far = d.seeks.length - n - same
          d.state.paused = true
          d.paint.seekTo(60.01) // paused: the picture does not run on, so the seek is made
          return { same, far, paused: d.seeks.length - n - same - far }
        })()
      JS
      assert_equal 0, out["same"]
      assert_equal 1, out["far"]
      assert_equal 1, out["paused"]
    end
  end
end
