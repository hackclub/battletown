module Dms
  module Pacing
    # A delight (a cheer, a milestone) never goes out alone when anything else is due: it rides as the first line of that message, if it fits in one line. It is
    # still its own DmSend (its own subject, variant, holdout and conversion), pointing at the message that carries it (`host_send_id`); it is marked sent or dropped
    # with that message. A delight in its holdout is recorded as held out and adds no line, as when it goes alone. A variant with pasted Block Kit
    # (DmVariant#blocks) never rides along: its `body` is only the notification text, and one line of it would drop the card the author made.
    module Folding
      MAX_LINE = 220

      Plan = Data.define(:candidate, :message, :variant, :text, :vars, :holdout)

      module_function

      # A Plan, or nil when it cannot ride along (no variant, Block Kit, cannot be filled in, longer than one line).
      def plan(state, candidate)
        message, reason = Dms::Engine.check(user: state.user, key: candidate.key, subject_key: candidate.subject_key, now: state.now)
        return nil if reason

        vars = candidate.vars.to_h.deep_stringify_keys.as_json.merge(candidate.buttons_vars.to_h.deep_stringify_keys.as_json)
        assignment = Dms::Assigner.assign(user: state.user, message: message)
        return Plan.new(candidate: candidate, message: message, variant: nil, text: nil, vars: vars, holdout: true) if assignment.holdout?

        variant = assignment.variant
        return nil unless variant&.renderable?(vars) && variant.blocks.blank?

        text = Dms::Template.render(variant.body, vars)
        text && fits?(text) ? Plan.new(candidate: candidate, message: message, variant: variant, text: text, vars: vars, holdout: false) : nil
      end

      def fits?(text) = !text.include?("\n") && text.length <= MAX_LINE

      # Records the delight once its host exists (nil host: the host did not go, so nothing is recorded).
      def commit(state, plan, host)
        return nil unless host

        DmSend.create!(user: state.user, dm_message: plan.message, dm_variant: plan.variant, subject_key: plan.candidate.subject_key, vars: plan.vars,
                       status: plan.holdout ? "held_out" : "queued", holdout: plan.holdout, host_send_id: plan.holdout ? nil : host.id)
      rescue ActiveRecord::RecordNotUnique
        nil
      end
    end
  end
end
