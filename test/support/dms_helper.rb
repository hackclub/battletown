# Helpers for the DM engine tests. A message made here is switched ON unless told otherwise (every message the app creates defaults to off; the tests
# need one that can go out). Nothing here reaches Slack: delivery goes through NotificationsHelper::FakeAdapter.
module DmsHelper
  LINK_BUTTON = { "label" => "Open it", "kind" => "link", "url_template" => "https://battletown.example/projects/{project_id}" }.freeze
  ACTION_BUTTON = { "label" => "Yes", "kind" => "action", "action_id" => "yes", "value_template" => "{project_id}", "style" => "primary" }.freeze

  def create_dm(key: "cheer", variants: nil, enabled: true, **attrs)
    message = DmMessage.create!({ key: key, name: key.humanize, trigger: "scheduled", enabled: enabled }.merge(attrs))
    (variants || [ { label: "plain", body: "Nice work, {name}!" } ]).each { |variant| message.variants.create!(variant) }
    message
  end

  def offer(user, key = "cheer", subject_key: "day-1", vars: { name: "Sam" }, **rest)
    Dms::Engine.offer(user: user, key: key, vars: vars, subject_key: subject_key, **rest)
  end

  # Offers what a message's own module says is due for the player right now, as the decider would (without the pacing rules): the module's candidate, then the engine.
  # nil when the module has nothing due. `method` is :candidate (or :commit_candidate for the commit message).
  def pacing_offer(mod, user, now: Time.current, method: :candidate)
    state = Dms::Pacing::State.new(user, now: now)
    candidate = mod.public_send(method, state)
    return nil unless candidate

    Dms::Engine.offer(user: user, key: candidate.key, subject_key: candidate.subject_key, vars: candidate.vars, buttons_vars: candidate.buttons_vars, now: now)
  end

  # Runs the block with `user` on the admin allowlist (ADMIN_HCA_UIDS).
  def make_admin(user)
    with_env("ADMIN_HCA_UIDS" => user.hca_uid) { yield }
  end
end
