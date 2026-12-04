module UnifiedYsws
  # The two things a submission row needs that are not on the ship: the player's details from Hack Club Auth and a link to the ship's screenshot.
  # Both are fetched at push time and live only in memory for that one request: nothing here is stored, logged or put in an error (a failure is a
  # short code). UnifiedYsws::Push turns each code into a status.
  module Sources
    # A short code that says why a source could not be read. `kind` is :signin (the player has to sign in again), :review (a person has to look),
    # :transient (try again later) or :store (image storage is not set up: stop the run).
    class Problem < StandardError
      attr_reader :code, :kind

      def initialize(code, kind)
        @code = code.to_s
        @kind = kind
        super("unified source: #{@code}")
      end
    end

    module_function

    # The player's name, primary email, birthday and primary address from Hack Club Auth, read with the sign-in token they left (HcaCredential).
    # Raises Problem: no usable token or a refused one (the token is forgotten, as the checkout forgets it) means a sign-in is needed; Hack Club
    # Auth being down is transient.
    def identity(user, http: Hca::Http.new, now: Time.current)
      credential = HcaCredential.find_by(user_id: user.id)
      token = credential&.token_or_nil
      raise Problem.new("no_credential", :signin) unless token && credential.usable?(now: now)

      found = Hca::Me.identity(token, http: http)
      credential.touch_used!(now: now)
      found
    rescue Hca::LookupError => error
      case error.code
      when :unauthorized
        # The token is dead (revoked by the player, or Hack Club Auth forgot it): keep nothing. Only the row read here: a sign-in that finished
        # meanwhile has stored a new token in it (a later connected_at).
        HcaCredential.where(id: credential.id, connected_at: credential.connected_at).delete_all if credential
        raise Problem.new("hca_unauthorized", :signin)
      when :not_available then raise Problem.new("hca_not_available", :signin)
      else raise Problem.new("hca_unavailable", :transient)
      end
    end

    # The ship's first screenshot that the player uploaded under the copy saying it goes to Hack Club (`hack_club_consent_at`), in R2. A screenshot
    # uploaded under the old promise ("Only you and the Battletown review team can see these") is NEVER sent: a ship with only those waits for a
    # person (screenshot_needs_consent). One in Postgres cannot be linked to (`r2:backfill` moves it).
    def screenshot_key(ship)
      images = ShipImage.where(ship_id: ship.id).order(:position).select(:id, :position, :storage_key, :hack_club_consent_at).to_a
      raise Problem.new("no_screenshot", :review) if images.empty?

      # The same choice the owner's screenshot list marks "Goes to Hack Club if approved" (one definition: UnifiedYsws::Consent.chosen).
      image = Consent.chosen(images)
      raise Problem.new("screenshot_needs_consent", :review) unless image
      raise Problem.new("screenshot_not_in_r2", :review) if image.storage_key.blank?

      image.storage_key
    end

    # A GET link to that picture which works for `ttl` seconds, signed locally (no request).
    def screenshot_url(key, ttl)
      ImageStore.presigned_get_url(key, expires_in: ttl)
    rescue ImageStore::NotConfigured
      raise Problem.new("screenshot_unavailable", :store)
    rescue ImageStore::Error
      raise Problem.new("screenshot_unavailable", :transient)
    end
  end
end
