require "digest"

module ImageStore
  # Read-only check that every row that points at an object still has a good one (rake r2:verify): HEAD each object and compare its size and its
  # recorded hash with the row's. With `full: true` it also reads each object back and hashes it (use that once before the contract release that
  # removes the Postgres copy). Writes nothing, anywhere. Counts only.
  module Verify
    Result = Data.define(:table, :checked, :ok, :missing, :size_mismatch, :sha_mismatch, :no_sha, :failed, :stopped)

    module_function

    def call(table, slot, full: false, batch: 50)
      tally = Hash.new(0)
      errors_in_a_row = 0
      stopped = false

      scope = slot.model.where.not(slot.key => nil)
      Maintenance.each_batch(scope, [ slot.key, slot.byte_size, slot.sha256 ], batch: batch) do |rows|
        rows.each do |_id, key, size, sha|
          outcome = check(key, size, sha, full)
          tally[outcome] += 1
          errors_in_a_row = outcome == :failed ? errors_in_a_row + 1 : 0
          stopped = errors_in_a_row >= Backfill::MAX_CONSECUTIVE_ERRORS
          break if stopped
        end
        break if stopped
      end

      Result.new(table: table, checked: tally.values.sum, ok: tally[:ok], missing: tally[:missing], size_mismatch: tally[:size_mismatch],
                 sha_mismatch: tally[:sha_mismatch], no_sha: tally[:no_sha], failed: tally[:failed], stopped: stopped)
    end

    def check(key, size, sha, full)
      head = ImageStore.head(key, profile: :batch)
      return :missing unless head
      return :size_mismatch unless head.byte_size == size
      return :sha_mismatch if head.sha256 && head.sha256 != sha
      return :no_sha if head.sha256.nil? && !full

      full ? check_body(key, size, sha) : :ok
    rescue NotConfigured, Unavailable
      :failed
    end

    # The whole object, hashed: the proof that what is in R2 is the row's picture byte for byte.
    def check_body(key, size, sha)
      body = ImageStore.get(key, expected_size: size, profile: :batch)
      Digest::SHA256.hexdigest(body) == sha ? :ok : :sha_mismatch
    rescue Unavailable => error
      case error.code
      when :missing_object then :missing
      when :size_mismatch then :size_mismatch
      else raise
      end
    end
    private_class_method :check_body
  end
end
