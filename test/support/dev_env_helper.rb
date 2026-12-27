# Makes Rails.env.development? true for the block (for the development-only dev login and the fake Hack Club Auth addresses).
module DevEnvHelper
  def as_development
    original = Rails.method(:env)
    Rails.define_singleton_method(:env) { ActiveSupport::EnvironmentInquirer.new("development") }
    yield
  ensure
    Rails.define_singleton_method(:env, original)
  end
end
