module Dms
  # The numbers behind the admin message pages. Test sends ("Send test to me") are never counted, here or anywhere.
  #
  # A "test" is the stretch since the message's test_started_at (everything, when it never had one): a new test shuffles who gets which variant, so the old
  # sends do not belong with the new ones.
  # - assigned: everyone the engine offered it to in the test (the holdout included).
  # - sent / clicked / opted out: of those whose message went out.
  # - converted: dm_sends.converted_at is set (what counts is set by the code that knows the outcome, for the holdout too). Its rate is over everyone assigned,
  #   so a variant and the holdout are compared on the same footing: that is the number that says whether sending helped.
  module Stats
    Z = 1.96 # 95%

    Row = Struct.new(:label, :variant, :holdout, :assigned, :sent, :clicked, :converted, :opted_out, keyword_init: true) do
      def click_rate = ratio(clicked, sent)
      def conversion_rate = ratio(converted, assigned)
      def click_interval = Stats.wilson(clicked, sent)
      def conversion_interval = Stats.wilson(converted, assigned)

      private

      def ratio(part, whole) = whole.to_i.zero? ? nil : part.to_f / whole
    end

    Summary = Struct.new(:assigned, :sent, :clicked, :converted, :sent_7d, :last_sent_at, keyword_init: true) do
      def click_rate = sent.to_i.zero? ? nil : clicked.to_f / sent
      def conversion_rate = assigned.to_i.zero? ? nil : converted.to_f / assigned
    end

    COLUMNS = <<~SQL.squish.freeze
      COUNT(*),
      COUNT(*) FILTER (WHERE status = 'sent'),
      COUNT(*) FILTER (WHERE status = 'sent' AND clicked_at IS NOT NULL),
      COUNT(*) FILTER (WHERE converted_at IS NOT NULL),
      COUNT(*) FILTER (WHERE opted_out_at IS NOT NULL)
    SQL

    module_function

    # The 95% Wilson score interval for `successes` out of `total`, as [low, high] fractions (nil when there is nobody). It stays inside 0..1 and is sensible
    # for small counts and for 0 or all.
    def wilson(successes, total)
      return nil if total.to_i <= 0

      n = total.to_f
      p = [ successes.to_f / n, 1.0 ].min
      z2 = Z * Z
      denominator = 1 + z2 / n
      centre = p + z2 / (2 * n)
      margin = Z * Math.sqrt((p * (1 - p) + z2 / (4 * n)) / n)
      [ [ (centre - margin) / denominator, 0.0 ].max, [ (centre + margin) / denominator, 1.0 ].min ]
    end

    # One row per variant (in id order), then the holdout, then (only when there are such sends) the variants that were deleted since.
    def for_message(message, all_time: false)
      scope = DmSend.where(dm_message_id: message.id, test: false)
      scope = scope.where(created_at: message.test_started_at..) if message.test_started_at && !all_time
      counts = scope.group(:dm_variant_id, :holdout).pluck(Arel.sql("dm_variant_id, holdout, #{COLUMNS}")).to_h { |variant_id, holdout, *numbers| [ [ variant_id, holdout ], numbers ] }
      rows = message.variants.map { |variant| build_row(variant.label, variant, false, counts.delete([ variant.id, false ])) }
      rows << build_row("No message (holdout)", nil, true, counts.delete([ nil, true ]))
      leftover = counts.values.transpose.map(&:sum)
      rows << build_row("Deleted variants", nil, false, leftover) if leftover.any?(&:positive?)
      rows
    end

    GifRow = Struct.new(:url, :sent, :clicked, :converted, keyword_init: true) do
      def click_rate = sent.to_i.zero? ? nil : clicked.to_f / sent
      def conversion_rate = sent.to_i.zero? ? nil : converted.to_f / sent
    end

    # One row per GIF that was actually sent in the test (most sent first): how many went out, how many were clicked, how many converted (over those sent).
    # Small counts: read it as a hint, not a verdict.
    def for_gifs(message, all_time: false)
      scope = DmSend.where(dm_message_id: message.id, test: false, status: "sent").where.not(gif_url: [ nil, "" ])
      scope = scope.where(created_at: message.test_started_at..) if message.test_started_at && !all_time
      scope.group(:gif_url).pluck(Arel.sql("gif_url, COUNT(*), COUNT(*) FILTER (WHERE clicked_at IS NOT NULL), COUNT(*) FILTER (WHERE converted_at IS NOT NULL)"))
           .map { |url, sent, clicked, converted| GifRow.new(url: url, sent: sent, clicked: clicked, converted: converted) }
           .sort_by { |row| [ -row.sent, row.url ] }
    end

    # { message id => Summary } for the index, in two queries.
    def summaries(messages)
      ids = messages.map(&:id)
      week = DmSend.where(dm_message_id: ids, test: false, status: "sent", sent_at: 7.days.ago..).group(:dm_message_id).count
      last = DmSend.where(dm_message_id: ids, test: false, status: "sent").group(:dm_message_id).maximum(:sent_at)
      counts = DmSend.joins(:dm_message).where(dm_message_id: ids, test: false, holdout: false)
                     .where("dm_messages.test_started_at IS NULL OR dm_sends.created_at >= dm_messages.test_started_at")
                     .group(:dm_message_id).pluck(Arel.sql("dm_message_id, #{COLUMNS}")).to_h { |id, *numbers| [ id, numbers ] }
      ids.to_h do |id|
        assigned, sent, clicked, converted, = counts.fetch(id, [ 0, 0, 0, 0, 0 ])
        [ id, Summary.new(assigned: assigned, sent: sent, clicked: clicked, converted: converted, sent_7d: week.fetch(id, 0), last_sent_at: last[id]) ]
      end
    end

    def build_row(label, variant, holdout, numbers)
      assigned, sent, clicked, converted, opted_out = numbers || [ 0, 0, 0, 0, 0 ]
      Row.new(label: label, variant: variant, holdout: holdout, assigned: assigned, sent: sent, clicked: clicked, converted: converted, opted_out: opted_out)
    end
    private_class_method :build_row
  end
end
