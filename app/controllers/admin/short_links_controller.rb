module Admin
  # Short links for staff (/admin/short_links): /<slug> sends people to a page with utm_* tags, so a link to hand out is made here and
  # not in the code. List (with each link's full address, tags, clicks and on/off), add, edit. A link is never deleted: switch it off
  # and its address becomes a normal 404. Every change is recorded in the staff audit trail (ids and field names only).
  class ShortLinksController < BaseController
    before_action :set_link, only: %i[edit update]

    def index
      @links = ShortLink.newest_first.to_a
    end

    def new
      @link = ShortLink.new(destination_path: "/", active: true)
    end

    def create
      @link = ShortLink.new(link_params)
      if save_link { audit("short_link_created", short_link_id: @link.id, active: @link.active) }
        redirect_to admin_short_links_path, notice: "Added #{@link.public_path}.", status: :see_other
      else
        render :new, status: :unprocessable_content
      end
    end

    def edit; end

    def update
      @link.assign_attributes(link_params)
      if save_link { audit("short_link_updated", short_link_id: @link.id, changed: (@link.saved_changes.keys - %w[updated_at]).join(" ")) }
        redirect_to admin_short_links_path, notice: "Saved #{@link.public_path}.", status: :see_other
      else
        render :edit, status: :unprocessable_content
      end
    end

    private

    def set_link = @link = ShortLink.find(params[:id])

    def link_params = params.expect(short_link: %i[slug utm_source utm_medium utm_campaign utm_content utm_term destination_path active])

    # Saves and writes the audit row in one transaction; a slug taken a moment ago by another admin is a form error, not a 500.
    def save_link
      ShortLink.transaction do
        raise ActiveRecord::Rollback unless @link.save

        yield
        true
      end
    rescue ActiveRecord::RecordNotUnique
      @link.errors.add(:slug, "is already used by another link")
      false
    end

    def audit(action, **metadata)
      AdminAudit.record!(actor: current_user, action: action, subject: @link, metadata: metadata)
    end
  end
end
