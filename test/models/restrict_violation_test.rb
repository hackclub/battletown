require "test_helper"

# PostgreSQL 18 reports ON DELETE RESTRICT as SQLSTATE 23001 where 17 reports 23503 (see
# config/initializers/restrict_violation_as_foreign_key.rb). The server here may be either, so raise the code by hand.
class RestrictViolationTest < ActiveSupport::TestCase
  def raise_sqlstate(code)
    ActiveRecord::Base.connection.execute("DO $$ BEGIN RAISE EXCEPTION 'x' USING ERRCODE = '#{code}'; END $$")
  end

  test "restrict_violation (23001) is an InvalidForeignKey, like foreign_key_violation (23503)" do
    assert_raises(ActiveRecord::InvalidForeignKey) { ActiveRecord::Base.transaction(requires_new: true) { raise_sqlstate("23001") } }
    assert_raises(ActiveRecord::InvalidForeignKey) { ActiveRecord::Base.transaction(requires_new: true) { raise_sqlstate("23503") } }
  end

  test "other integrity errors keep their own class" do
    assert_raises(ActiveRecord::RecordNotUnique) { ActiveRecord::Base.transaction(requires_new: true) { raise_sqlstate("23505") } }
    assert_raises(ActiveRecord::CheckViolation) { ActiveRecord::Base.transaction(requires_new: true) { raise_sqlstate("23514") } }
  end
end
