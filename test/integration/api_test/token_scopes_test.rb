# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::TokenScopesTest < Redmine::ApiTest::Base
  def teardown
    User.current = nil
    super
  end

  def test_api_scoped_token_should_allow_permitted_action
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api',
                          :scopes => 'view_issues')
    get '/issues.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end

  def test_api_scoped_token_should_deny_unpermitted_action
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api',
                          :scopes => 'view_time_entries')
    post '/projects/ecookbook/issues.json',
         :params => {:issue => {:subject => 'test', :tracker_id => 1}}.to_json,
         :headers => {
           'X-Redmine-API-Key' => token.plain_value,
           'Content-Type' => 'application/json'
         }
    assert_response :forbidden
  end

  def test_api_unscoped_token_should_allow_all_actions
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api')
    get '/issues.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end

  def test_api_scoped_token_via_basic_auth_should_limit_permissions
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api',
                          :scopes => 'view_issues')
    get '/issues.json', :headers => credentials(token.plain_value, 'X')
    assert_response :ok
  end

  def test_api_scoped_admin_token_without_admin_scope_should_not_act_as_admin
    admin = User.find(1)
    token = Token.create!(:user => admin, :action => 'api',
                          :scopes => 'view_issues')
    get '/users.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :forbidden
  end
end
