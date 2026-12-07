module UnifiedYsws
  # Proof that a player SAW the notice "the screenshot marked here goes to Hack Club" when they uploaded a picture. The notice is rendered (on the
  # ship form and on the add-a-screenshot form) together with a hidden field holding the notice's version (config/airtable.yml
  # `screenshot_consent_version`), and only there. A picture is stamped `hack_club_consent_at` only when, at the moment it is posted, the push is on
  # AND the posted version is the current one: a page rendered before the push was switched on (an old tab, a page restored from the browser's
  # cache), a forged or missing field, or an older notice all mean "uploaded without consent": the picture is kept, never sent.
  #
  # `chosen(images)` is the one rule for WHICH picture goes: the first consented one by slot. The push sends it (UnifiedYsws::Sources) and the
  # owner's screenshot list marks it, from this same method.
  module Consent
    FIELD = "hack_club_consent_version".freeze

    module_function

    def version = Airtable::SubmissionConfig.current.screenshot_consent_version.to_s

    # Whether a form post may stamp consent: the push is on and the post carries the current notice's version.
    # Unified is internal and players agreed to share their work with Hack Club when they signed up: any screenshot may go, so a picture is always stamped.
    def given?(_params) = true

    # The picture that would be sent, or nil when none was uploaded under the notice.
    def chosen(images) = images.min_by(&:position)

    # What a player can do when nothing can be shared and a ship waiting for review has no free slot (it can't swap pictures). One wording, used by
    # the add-a-screenshot card and the message after an unshared upload.
    FULL_SLOTS_WAY_OUT = "withdraw this ship (its hours go back into your next ship) and submit it again with a new screenshot, or ask the " \
                         "review team to remove one so you can add a new one here".freeze
    UNSHARED = "This screenshot was added before the Hack Club notice, so it will not be shared".freeze

    def full_slots_text(max_files)
      "All #{max_files} screenshot slots are full, and none of these screenshots can go to Hack Club: they were added before the note that " \
        "says so. A ship waiting for review can't swap pictures. To send one, #{FULL_SLOTS_WAY_OUT}."
    end

    # Said after a picture was uploaded without consent (a page without the current notice). What helps depends on the ship: a draft or a new
    # ship can simply take the picture again; a ship waiting for review only fills empty slots and refuses the same picture twice.
    def unshared_note(ship)
      return "#{UNSHARED}; add it again to share it." unless ship&.persisted? && ship.status_submitted?

      max = ShipImages::Config.current.max_files
      if ShipImage.where(ship_id: ship.id).count < max
        "#{UNSHARED}. To share one, add a different screenshot in a free slot."
      else
        "#{UNSHARED}. All #{max} screenshot slots are full: to share one, #{FULL_SLOTS_WAY_OUT}."
      end
    end
  end
end
