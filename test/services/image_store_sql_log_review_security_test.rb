require "test_helper"

# Review (privacy): filter_parameters is extended with :storage_key and friends "so SQL bind values never print an object key", and the code says a key is
# never in a log. The outbox insert is built by insert_all, which writes its values INTO the SQL text (no bind), so the key of every object queued for
# deletion (including a person's, written by Privacy::Deleter) is printed by the SQL log whenever the log level is debug (RAILS_LOG_LEVEL=debug) and is
# in the message of any ActiveRecord error that carries the statement.
class ImageStoreSqlLogReviewSecurityTest < ActiveSupport::TestCase
  test "queueing a key for deletion does not print the key in the SQL log" do
    key = ImageStore::Keys.generate(:ship)
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.level = Logger::DEBUG
    original = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = logger
    begin
      ImageStore::Deletions.enqueue([ key ])
    ensure
      ActiveRecord::Base.logger = original
    end

    assert_not_includes io.string, key
    assert_not_includes io.string, key.split("/").last.delete_suffix(".webp")
  end
end
