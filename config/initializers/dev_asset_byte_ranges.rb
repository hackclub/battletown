# Development only. Safari plays a video only from a server that answers byte-range requests with 206 Partial Content: it
# asks for the file in ranges, and it seeks (which is how a recording loops) with another range request. Production serves
# compiled assets as files, which do answer ranges. Propshaft's development server sends the whole file with 200 whatever
# was asked, so in Safari a docs recording played once, stopped at its end and went blank when started again (Armand,
# 2026-12-16). This gives development the same answer production gives, for video files under /assets only.
if Rails.env.development?
  class DevAssetByteRanges
    def initialize(app) = @app = app

    def call(env)
      status, headers, body = @app.call(env)
      return [ status, headers, body ] unless status == 200 && env["HTTP_RANGE"] && env["PATH_INFO"].match?(%r{\A/assets/.+\.(mp4|webm)\z})

      data = +""
      body.each { |part| data << part }
      body.close if body.respond_to?(:close)
      ranges = Rack::Utils.get_byte_ranges(env["HTTP_RANGE"], data.bytesize)
      return [ status, headers, [ data ] ] if ranges.nil? || ranges.size != 1
      range = ranges.first
      part = data.byteslice(range.begin, range.size)
      headers = headers.merge("content-range" => "bytes #{range.begin}-#{range.end}/#{data.bytesize}", "content-length" => part.bytesize.to_s, "accept-ranges" => "bytes")
      [ 206, headers, [ part ] ]
    end
  end

  # In front of Propshaft::Server, which answers /assets itself and never calls anything after it.
  Rails.application.config.middleware.insert_before Propshaft::Server, DevAssetByteRanges
end
