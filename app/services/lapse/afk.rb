require "open3"
require "timeout"

module Lapse
  # Idle stretches of a Lapse recording, found the way Telescreen's "AFK review" does (hackclub/telescreen, server/utils/lapse-afk-detect.ts and
  # shared/workbench/lapse/afk.ts, algorithm version 4): ffmpeg reads the video file, shrinks every frame to 64x36 grey and scores how much it changed from
  # the one before (scdet's mean absolute frame difference). Frames that changed by 0.05 or less are idle, and a run of idle frames spanning more than 60
  # seconds of the real recording is an AFK stretch. Video time is mapped to real recording time by ratio (the video is a sped-up timelapse). It needs
  # only the video file Lapse's public API already gives us (no key), but it needs `ffmpeg` on the machine and takes a while on a long video: callers
  # cache the answer.
  #
  # Reliability: it sees only what is on screen. A screen that is static while the person is at the desk (reading, thinking, watching something) is
  # flagged as well; that is why the reviewer can paint over it. Telescreen asks two idle frames in a row for Lookout recordings (a snapshot a minute
  # apart) and one for legacy ones; we cannot tell which a recording is from the public API, so we use two, which finds fewer false stretches.
  module Afk
    THRESHOLD = 0.05
    MIN_SECONDS = 60
    MIN_SAMPLES = 2
    TIMEOUT = 240

    FRAME = /\Aframe:\d+\s+pts:\d+\s+pts_time:(\S+)/
    MAFD = /\Alavfi\.scd\.mafd=(\S+)/

    module_function

    def available? = system("ffmpeg", "-version", out: File::NULL, err: File::NULL) == true

    # [[start, end]] in real seconds, or nil when ffmpeg is missing, the video cannot be read or it takes too long.
    def intervals(url, recording_seconds, command: nil)
      return nil unless url.to_s.start_with?("https://", "http://") && recording_seconds.to_f.positive?

      frames = frames(url, command)
      return nil if frames.nil? || frames.empty?

      video = frames.last[0]
      samples = frames.each_with_index.map do |(seconds, changed), index|
        { at: video.positive? ? [ seconds / video * recording_seconds, recording_seconds ].min : 0.0, changed: index.zero? ? false : changed }
      end
      find(samples, recording_seconds: recording_seconds)
    end

    # The Telescreen routine, ported: samples are { at:, changed: }.
    def find(samples, recording_seconds: Float::INFINITY, min_samples: MIN_SAMPLES)
      return [] if samples.size < 2 || recording_seconds < MIN_SECONDS

      ordered = samples.sort_by { |sample| sample[:at] }
      found = []
      start = ordered.first[:at]
      count = 1
      flush = lambda do |finish|
        found << [ start.round, finish.round ] if finish - start > MIN_SECONDS && count >= min_samples
      end
      (1...ordered.size).each do |index|
        sample = ordered[index]
        unless sample[:changed]
          count += 1
          next
        end
        flush.call(ordered[index - 1][:at])
        start = sample[:at]
        count = 1
      end
      flush.call(ordered.last[:at])
      found
    end

    # [[video seconds, changed]] for every frame, from ffmpeg reading the url itself.
    def frames(url, command)
      args = [ command || "ffmpeg", "-hide_banner", "-nostdin", "-protocol_whitelist", "http,https,tcp,tls,crypto", "-i", url,
               "-vf", "scale=64:36,format=gray,scdet=threshold=0,metadata=print:file=-", "-f", "null", "-" ]
      frames = []
      pending = nil
      ok = true
      Timeout.timeout(TIMEOUT) do
        Open3.popen3(*args) do |stdin, stdout, stderr, thread|
          stdin.close
          drain = Thread.new { stderr.each_line { nil } }
          stdout.each_line do |line|
            if (match = FRAME.match(line)) then pending = match[1].to_f
            elsif pending && (match = MAFD.match(line))
              frames << [ pending, match[1].to_f > THRESHOLD ]
              pending = nil
            end
          end
          drain.join
          ok = thread.value.success?
        end
      end
      ok ? frames : nil
    rescue Errno::ENOENT, Timeout::Error, SystemCallError
      nil
    end
  end
end
