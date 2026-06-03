# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::TokenLifecycleTest < Redmine::ApiTest::Base
  fixtures :users, :members, :member_roles, :roles, :projects

  def test_full_api_token_lifecycle
    user = User.generate!

    token = Token.create!(user: user, action: 'api')
    plain = token.plain_value
    assert_not_nil plain
    assert_equal 64, token.value.length

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :ok
    parsed = JSON.parse(response.body)
    assert_equal user.login, parsed['user']['login']

    assert_not_includes response.body, plain
    assert_not_includes response.body, token.value

    token.reload
    assert_not_nil token.last_used_on

    token.update_column(:expires_on, 1.second.ago)

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :unauthorized
  end

  def test_full_pat_lifecycle_with_scopes
    user = User.find(2)

    token = Token.create!(user: user, action: 'pat', name: 'lifecycle test',
                          scopes: 'view_issues', expires_on: 30.days.from_now)
    plain = token.plain_value

    with_settings :rest_api_enabled => '1', :login_required => '1' do
      get '/issues.json', headers: {'X-Redmine-API-Key' => plain}
      assert_response :ok

      post '/issues.json',
           params: {issue: {project_id: 1, tracker_id: 1, subject: 'Denied'}},
           headers: {'X-Redmine-API-Key' => plain}
      assert_response :forbidden

      token.update_column(:expires_on, 1.second.ago)

      get '/issues.json', headers: {'X-Redmine-API-Key' => plain}
      assert_response :unauthorized
    end
  end

  def test_token_regeneration_invalidates_old_token
    user = User.generate!

    token1 = Token.create!(user: user, action: 'api')
    plain1 = token1.plain_value

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain1}
    assert_response :ok

    token2 = Token.create!(user: user, action: 'api')
    plain2 = token2.plain_value
    assert_not_equal plain1, plain2

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain1}
    assert_response :unauthorized

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain2}
    assert_response :ok
  end

  def test_revoked_token_should_be_rejected
    user = User.generate!
    token = Token.create!(user: user, action: 'api')
    plain = token.plain_value

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :ok

    token.destroy

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :unauthorized
  end

  def test_locked_user_token_should_be_rejected
    user = User.generate!
    token = Token.create!(user: user, action: 'api')
    plain = token.plain_value

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :ok

    user.lock!

    get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
    assert_response :unauthorized
  end
end
