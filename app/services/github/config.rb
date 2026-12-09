module Github
  # Whether commit marks run at all. They need a GitHub OAuth app (GITHUB_CLIENT_ID and GITHUB_CLIENT_SECRET); with none, nothing on the dashboard asks for
  # a commit (the next step behaves as if marks did not exist). Development with none uses the fake GitHub (Github::DevFake).
  module Config
    module_function

    def client_id = Rails.configuration.x.github.client_id
    def client_secret = Rails.configuration.x.github.client_secret
    def configured? = client_id.present? && client_secret.present?
    def dev_fake? = Rails.configuration.x.github.dev_fake == true
    def enabled? = configured? || dev_fake?
  end
end
