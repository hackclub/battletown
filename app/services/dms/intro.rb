module Dms
  # The intro DM: the first engine DM every player gets, once, at sign-up (Dms::Intro.offer, called when onboarding completes and when a Slack id first
  # appears). It tells them what the messages are for and carries the Unsubscribe button. While the "intro" message is enabled, Dms::Engine.offer lets no other
  # message through to a person who has not been sent it (the gate), so people who signed up before it existed get it before anything else. With the message off
  # the gate does not apply, so turning it off never blocks the other messages.
  #
  # The copy is {prize}: the name of the prize the player picked in onboarding. A person with no picked prize cannot be sent it (the variant is not
  # renderable), and the gate keeps holding their other DMs until they have one. The intro takes no part in the global caps, is offered at most once per
  # person, and a person who muted engine DMs is never sent it.
  module Intro
    KEY = "intro".freeze

    module_function

    def subject_key(user) = "intro:#{user.id}"

    # Offers the intro to `user`. Never raises (it runs inside sign-up and sign-in), and returns the DmSend or nil like Engine.offer.
    def offer(user, now: Time.current)
      return nil unless user&.onboarded?

      prize = user.prize_key.present? ? Prize.find(user.prize_key) : nil
      Engine.offer(user: user, key: KEY, subject_key: subject_key(user), vars: { prize: prize&.name }.compact, now: now)
    rescue StandardError => e
      Rails.logger.warn("dms.intro_error class=#{e.class.name}")
      nil
    end

    # True while the gate holds other messages back from this person: the intro is enabled and they have not been sent it. An intro that failed or was
    # skipped for good does not hold them (it can never be offered again).
    def pending?(user)
      message = DmMessage.find_by(key: KEY)
      return false unless message&.enabled?

      history = DmSend.where(user_id: user.id, dm_message_id: message.id, test: false)
      !history.where(status: %w[sent skipped failed]).exists?
    end
  end
end
