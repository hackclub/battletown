# One person a YSWS program's own team says took part (Terra's list, loaded by staff at /admin/terra: Admin::YswsImportsController#participants). Only a keyed
# one-way digest of the person's email is stored (`email_digest`), never the address: the readable list lives with the Terra team, not here. Rows are added by a
# paste and removed only by a "Replace list" paste; removing one never takes back a bonus already paid (the ledger row stays).
#
# THE LIST IS ONLY FOR MATCHING INSIDE BATTLETOWN (Terra team's hard limit): nothing may ever email, DM or otherwise contact people from it. It cannot be
# read back anyway.
#
# The digest is HMAC-SHA256 of the normalized email (YswsShip.normalize: trimmed, lowercased), keyed with a key derived from the app secret. If secret_key_base ever
# changes, every digest stops matching and the list must be pasted again. This one function is the only place a digest is made: loading, eligibility and the
# admin lookup all use it.
class YswsParticipant < ApplicationRecord
  DIGEST_CONTEXT = "ysws participant email digest v1".freeze
  DIGEST_FORMAT = /\A[0-9a-f]{64}\z/

  validates :ysws, inclusion: { in: YswsImport::PARTICIPANT_PROGRAMS }
  validates :email_digest, format: { with: DIGEST_FORMAT }

  # The digest of an email, or nil for a blank one.
  def self.digest(email)
    key = YswsShip.normalize(email)
    return if key.blank?

    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key(DIGEST_CONTEXT, 32), key)
  end

  # Whether the program's list holds this email (any spelling of case and spaces).
  def self.listed?(program, email)
    digest = digest(email)
    digest.present? && exists?(ysws: program, email_digest: digest)
  end
end
