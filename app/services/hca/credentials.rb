module Hca
  # Ending a person's stored Hack Club Auth credential (HcaCredential): on sign-out, and for the data-deletion service. Best effort
  # by design: Hack Club Auth being slow or down never blocks a sign-out or a deletion, and nothing is raised or logged but a count.
  module Credentials
    module_function

    # Sign-out: the row goes first (so nothing slow can leave it behind), then Hack Club Auth is asked to revoke the token.
    # Returns how many tokens Hack Club Auth acknowledged revoking.
    def sign_out(user)
      return 0 unless user

      tokens = HcaCredential.tokens_for(user.id)
      HcaCredential.where(user_id: user.id).delete_all
      revoke(tokens)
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
