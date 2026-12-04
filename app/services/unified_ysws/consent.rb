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
    def given?(params) = Features.enabled?(:unified_airtable) && params[FIELD].to_s == version

    # The picture that would be sent, or nil when none was uploaded under the notice.
    def chosen(images) = images.select(&:hack_club_consent_at).min_by(&:position)
  end
end
