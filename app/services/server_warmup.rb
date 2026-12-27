# The first requests after a deploy used to pay for the process's start-up: opening the database connection (and its type map), reading every
# table's columns the first time a page touched it, and compiling the landing page's templates. Production redeploys on every merge, the
# container has half a CPU, and the first visitors after a deploy waited seconds (up to a minute when the three request threads were all busy).
#
# config.ru runs this in production before Puma starts listening, so the work happens while the previous container is still serving: the
# platform only routes traffic here once /up answers, and /up cannot answer until Puma listens. Nothing here may stop the server from starting:
# every step is best effort, and a failure is logged by class name only.
#
#   ServerWarmup.call   # => { schema: 57, pages: { "/" => 200, "/manifest.json" => 200 } }
module ServerWarmup
  # Signed-out pages that are safe to render for nobody: the same for every visitor and they write nothing for a bot (Analytics ignores a
  # request without a browser user agent).
  PAGES = %w[/ /manifest.json].freeze

  module_function

  def call(app: Rails.application, logger: Rails.logger)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = { schema: load_schema(logger), pages: render_pages(app, logger) }
    logger.info("Server warm-up: #{result[:schema]} tables, pages #{result[:pages]} in #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round}ms")
    result
  end

  # Opens the connection and reads every model's columns (one query per table, here instead of in somebody's first request). Models of gems
  # whose tables this database does not have (Solid Queue's) are skipped: the table list is one query, read once.
  def load_schema(logger)
    models = ActiveRecord::Base.descendants.reject { |model| model.abstract_class? || !model.table_name }
    ActiveRecord::Base.with_connection do
      models.count do |model|
        next false unless model.table_exists?

        model.load_schema
        true
      rescue StandardError
        false
      end
    end
  rescue StandardError => error
    logger.warn("Server warm-up: schema skipped (#{error.class})")
    0
  end

  def render_pages(app, logger)
    host = Array(app.config.hosts).find { |entry| entry.is_a?(String) } || "localhost"
    PAGES.index_with do |path|
      env = Rack::MockRequest.env_for("https://#{host}#{path}", "HTTP_HOST" => host, "HTTPS" => "on", "REMOTE_ADDR" => "127.0.0.1")
      status, _headers, body = app.call(env)
      body.close if body.respond_to?(:close)
      status
    rescue StandardError => error
      logger.warn("Server warm-up: #{path} skipped (#{error.class})")
      nil
    end
  end
end
