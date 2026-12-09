require "test_helper"

class Github::ReposTest < ActiveSupport::TestCase
  setup do
    @github_client_id = Rails.configuration.x.github.client_id
    Rails.configuration.x.github.client_id = "test-client"
    @user = User.create!(hca_uid: "ident!gh-#{SecureRandom.hex(6)}")
  end

  teardown { Rails.configuration.x.github.client_id = @github_client_id }

  def connect = GithubConnection.create!(user: @user, github_uid: "1234", login: "octo", access_token: "gho_secret", scopes: "read:user", connected_at: Time.current)

  test "without a connection there is no list" do
    assert_equal :no_connection, Github::Repos.for(user: @user).status
  end

  test "it keeps GitHub's order and drops names a project could not use" do
    connect
    rows = [ { "full_name" => "octo/b" }, { "full_name" => "octo/a" }, { "full_name" => "octo/b" }, { "full_name" => "not a repo" } ]
    stub_method(Github::Api, :get, ->(*, **) { [ 200, JSON.generate(rows) ] }) do
      assert_equal %w[octo/b octo/a], Github::Repos.for(user: @user.reload).names
    end
  end

  test "an error, bad JSON or a rejected token is :error, and a rejected token needs a reconnect" do
    connection = connect
    stub_method(Github::Api, :get, ->(*, **) { [ 500, "{}" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { [ 200, "nope" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { raise "boom" }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    stub_method(Github::Api, :get, ->(*, **) { [ 401, "{}" ] }) { assert_equal :error, Github::Repos.for(user: @user.reload).status }
    assert connection.reload.needs_reconnect?
  end
end
