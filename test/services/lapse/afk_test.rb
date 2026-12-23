require "test_helper"
require "socket"
require "tmpdir"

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

  # What ffmpeg's `metadata=print:file=-` writes for three frames, as Lapse::Afk.frames parses it.
  REAL_OUTPUT = <<~OUT
    frame:0    pts:0       pts_time:0
    lavfi.scd.mafd=0.000
    lavfi.scd.score=0.000
    lavfi.scd.time=0
    frame:1    pts:1       pts_time:0.25
    lavfi.scd.mafd=0.012
    lavfi.scd.score=0.012
    lavfi.scd.time=0.25
    frame:2    pts:2       pts_time:0.5
    lavfi.scd.mafd=1.870
    lavfi.scd.score=1.870
    lavfi.scd.time=0.5
  OUT

  test "reads ffmpeg's metadata output: frames that changed by more than 0.05 are changes" do
    Dir.mktmpdir do |dir|
      script = File.join(dir, "fake-ffmpeg")
      File.write(script, "#!/bin/sh\ncat <<'EOF'\n#{REAL_OUTPUT}EOF\n")
      File.chmod(0o755, script)
      assert_equal [ [ 0.0, false ], [ 0.25, false ], [ 0.5, true ] ], Lapse::Afk.frames("https://cdn.example/x.mp4", script)
    end
  end

  # The real ffmpeg on a real clip (test/fixtures/files/afk_idle_then_active.mp4: 3 s of one flat color, then 3 s of a moving test picture, 4 frames a second),
  # served over HTTP from this process the way Lapse serves a recording. Skipped where ffmpeg is not installed.
  test "ffmpeg finds the idle start of a real clip and maps it onto the recording's time" do
    skip "ffmpeg is not installed here (production's image and CI install it)" unless Lapse::Afk.available?

    data = File.binread(Rails.root.join("test/fixtures/files/afk_idle_then_active.mp4"))
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        client = server.accept
        Thread.new(client) do |socket|
          headers = []
          while (line = socket.gets) && line != "\r\n" do headers << line end
          start = headers.filter_map { |header| header[/\Arange: bytes=(\d+)-/i, 1]&.to_i }.first
          if start
            body = data.byteslice(start..)
            socket.write "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes #{start}-#{data.bytesize - 1}/#{data.bytesize}\r\nContent-Length: #{body.bytesize}\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
          else
            body = data
            socket.write "HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
          end
          socket.write body
        rescue SystemCallError, IOError
          nil
        ensure
          socket.close
        end
      end
    end
    url = "http://127.0.0.1:#{server.addr[1]}/clip.mp4"

    # 24 frames over 5.75 s of video; the first 12 are the flat color. A 600 s recording: 3 s of video idle is 287 s of it.
    found = Lapse::Afk.intervals(url, 600)
    assert_equal [ [ 0, 287 ] ], found

    # A recording of a minute or less has no idle stretch worth reporting.
    assert_equal [], Lapse::Afk.intervals(url, 30)
  ensure
    thread&.kill
    server&.close
  end
end
