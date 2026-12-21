# Runs Terra's milestone catch-up scan (YswsImport::Milestone::PayPending) in the background: queued right after staff load Terra's list, so people already past
# the line are paid without waiting for the next cron run. Never raises; the scan is idempotent, so a repeat or a race with the cron run pays nobody twice.
class YswsMilestoneScanJob < ApplicationJob
  queue_as :default

  def perform
    YswsImport::Milestone::PayPending.scan
  rescue StandardError => error
    Rails.logger.warn("YswsMilestoneScanJob failed (#{error.class.name})")
  end
end
