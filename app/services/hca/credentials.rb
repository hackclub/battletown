module Hca
  # Ending a person's stored Hack Club Auth credential (HcaCredential): on sign-out, and for the data-deletion service. Best effort
  # by design: Hack Club Auth being slow or down never blocks a sign-out or a deletion, and nothing is raised or logged but a count.
  module Credentials
    module_function

    # Sign-out: the row is first marked unusable (so nothing slow can leave a usable token behind), then Hack Club Auth is asked to
    # revoke the token. A row whose token Hack Club Auth acknowledged revoking is dead, so it is deleted; otherwise (Hack Club Auth
    # down, the development fake, an unreadable token) it stays, marked unusable, until the next sign-in replaces it. Only the row
    # read here is touched: a sign-in that finished meanwhile has stored a new token (a later connected_at). Returns how many tokens
    # Hack Club Auth acknowledged revoking.
    def sign_out(user)
      return 0 unless user

      rows = HcaCredential.where(user_id: user.id).to_a
      return 0 if rows.empty?

      rows.each { |row| HcaCredential.where(id: row.id, connected_at: row.connected_at).update_all(needs_reauth: true) }
      tokens = rows.filter_map(&:token_or_nil)
      revoked = revoke(tokens)
      if tokens.any? && revoked == tokens.size
        rows.each { |row| HcaCredential.where(id: row.id, connected_at: row.connected_at).delete_all }
      end
      revoked
    rescue StandardError
      0
    end

    # Asks Hack Club Auth to revoke these tokens. The row stays (Privacy::Deleter lets the database cascade it, so its counts are the
    # same on a dry run). The fake development token is never sent anywhere.
    def revoke(tokens)
      real = Array(tokens).reject { |token| DevFake.token?(token) }
      real.empty? ? 0 : TokenRevoker.call(*real)
    rescue StandardError
      0
    end
  end
end
