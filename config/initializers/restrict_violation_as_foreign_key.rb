# A row that something still references (ON DELETE RESTRICT) is refused with SQLSTATE 23503, foreign_key_violation, on the PostgreSQL we
# develop on (17) and with 23001, restrict_violation, on newer servers (CI runs the latest image). Active Record only turns 23503 into
# ActiveRecord::InvalidForeignKey, and the app (a picture a boss uses, an option an order picked, a boss a ship counts for) rescues
# InvalidForeignKey to keep that history. Treat both codes as the same thing so the rescue works on either server.
module RestrictViolationAsInvalidForeignKey
  RESTRICT_VIOLATION = "23001".freeze

  private

  def translate_exception(exception, message:, sql:, binds:)
    if exception.respond_to?(:result) && exception.result.try(:error_field, PG::PG_DIAG_SQLSTATE) == RESTRICT_VIOLATION
      return ActiveRecord::InvalidForeignKey.new(message, sql: sql, binds: binds, connection_pool: @pool)
    end

    super
  end
end

ActiveSupport.on_load(:active_record_postgresqladapter) do
  prepend RestrictViolationAsInvalidForeignKey
end
