require "omniauth-oauth2"

module OmniAuth
  module Strategies
    # GitHub OAuth, for the dashboard's commit marks (Github::Commits). Provider name "github": POST /auth/github, GET /auth/github/callback.
    # Account linking like Hackatime's, never sign-in: the request phase refuses unless the visitor already has a signed-in session. The scope is
    # `read:user` only (the `repo` scope, needed for private repositories, is deliberately not asked for). Only the GitHub user id and login are read.
    class Github < OmniAuth::Strategies::OAuth2
      option :name, "github"
      option :scope, "read:user"
      option :authorize_options, [ :scope ]
      option :signed_in_session_key, "user_id"
      option :client_options,
        site: "https://github.com",
        authorize_url: "/login/oauth/authorize",
        token_url: "/login/oauth/access_token",
        connection_opts: { request: { open_timeout: 5, timeout: 10 } }

      uid { raw_info["id"].to_s }

      info { { nickname: raw_info["login"].to_s } }

      credentials do
        { "token" => access_token.token, "scope" => (access_token.params["scope"].presence || options.scope) }
      end

      def request_phase
        key = options.signed_in_session_key
        return fail!(:not_signed_in) if key && session[key].blank?

        super
      end

      # The registered redirect URI, without the code and state query string the base class would append.
      def callback_url
        options.redirect_uri.presence || (full_host + callback_path)
      end

      def raw_info
        @raw_info ||= access_token.get("https://api.github.com/user", headers: { "Accept" => "application/vnd.github+json" }).parsed
      end
    end
  end
end
