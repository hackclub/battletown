require "digest"

module Dms
  # Who is held out and who gets which variant. Stable: the same person, message and test always get the same answer, in any process (the hash is
  # SHA-256, never String#hash, which differs between processes).
  #
  # The bucket is a number 0..9999 from "user id : message key : test_started_at". The first holdout_percent of the buckets are the holdout (nothing is sent
  # and the row is kept as the baseline). The rest are split between the active variants by weight, in id order. Once a winner is picked (winner_variant_id)
  # everyone gets that variant and there is no holdout. Moving test_started_at starts a fresh test with a fresh shuffle.
  module Assigner
    BUCKETS = 10_000

    Assignment = Struct.new(:holdout, :variant, keyword_init: true) do
      def holdout? = holdout == true
    end

    module_function

    def bucket(user, message)
      Digest::SHA256.hexdigest("#{user.id}:#{message.key}:#{message.test_started_at.to_i}")[0, 8].to_i(16) % BUCKETS
    end

    # `variants` defaults to the message's active ones. variant is nil when there is none to give.
    def assign(user:, message:, variants: message.active_variants.to_a)
      winner = message.winner_variant
      return Assignment.new(holdout: false, variant: winner.active? ? winner : nil) if winner

      position = bucket(user, message)
      cut = message.holdout_percent * BUCKETS / 100
      return Assignment.new(holdout: true, variant: nil) if position < cut

      Assignment.new(holdout: false, variant: weighted(variants.sort_by(&:id), position - cut, BUCKETS - cut))
    end

    def weighted(variants, offset, span)
      total = variants.sum(&:weight)
      return nil if total.zero?

      target = offset * total / span
      running = 0
      variants.find { |variant| (running += variant.weight) > target }
    end
    private_class_method :weighted
  end
end
