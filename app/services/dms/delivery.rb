module Dms
  # Keeps a DmSend in step with its outbox row. The dispatcher calls `record` at each end of a "dm" row's life, so a send never stays "queued" (and
  # never blocks the person's caps) after the row is cancelled, skipped or failed.
  module Delivery
    CODE_FORMAT = /\A[a-z0-9_]{1,40}\z/

    module_function

    # status: :sent (detail is the Slack::Result: channel and ts are kept), :skipped (detail is a code: not_delivered by an adapter that does not really
    # deliver, or the cancel code), :failed (detail is the error code). Only a queued send moves.
    def record(row, status, detail = nil, now: Time.current)
      send = DmSend.find_by(id: row.subject_id, user_id: row.user_id, status: "queued")
      return unless send

      case status
      when :sent then send.update!(status: "sent", sent_at: now, slack_channel: detail&.channel, slack_ts: detail&.ts, skip_reason: nil)
      else send.update!(status: status.to_s, skip_reason: detail.to_s.match?(CODE_FORMAT) ? detail.to_s : "unknown_error")
      end
    end
  end
end
