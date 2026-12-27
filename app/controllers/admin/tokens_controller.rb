module Admin
  # Your tokens for the admin MCP server (AdminMcp): make one, see yours, revoke one. A token is shown once, when it is made, with the command that
  # adds the server to Claude. Each staff member's tokens are their own: nobody sees or revokes another's. Making and revoking one is audited.
  class TokensController < BaseController
    def index
      @tokens = tokens
    end

    # Rendered, not redirected, so the token never travels in a flash or a session: it is on this page once and nowhere else.
    def create
      token, record = AdminToken.transaction do
        made = AdminToken.generate!(user: current_user, name: params[:name])
        AdminAudit.record!(actor: current_user, action: "admin_token_created", subject: made.last, metadata: { token_id: made.last.id })
        made
      end
      @new_token = token
      @new_record = record
      @tokens = tokens
      render :index
    rescue ActiveRecord::RecordInvalid => error
      @tokens = tokens
      @error = error.record.errors.full_messages.first
      render :index, status: :unprocessable_entity
    end

    def destroy
      token = current_user.admin_tokens.find_by(id: params[:id]) or not_found
      unless token.revoked?
        AdminToken.transaction do
          token.revoke!
          AdminAudit.record!(actor: current_user, action: "admin_token_revoked", subject: token, metadata: { token_id: token.id })
        end
      end
      redirect_to admin_tokens_path, notice: "Revoked. Claude can no longer use it.", status: :see_other
    end

    private

    def tokens = current_user.admin_tokens.newest_first
  end
end
