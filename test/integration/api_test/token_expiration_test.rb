# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::TokenExpirationTest < Redmine::ApiTest::Base
  def teardown
    User.current = nil
    super
  end

  def test_api_should_accept_non_expired_token_via_header
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api',
                          :expires_on => 30.days.from_now)
    get '/users/current.xml', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end

  def test_api_should_reject_expired_token_via_header
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    token.update_column(:expires_on, 1.hour.ago)
    get '/users/current.xml', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :unauthorized
  end

  def test_api_should_accept_non_expired_token_via_param
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api',
                          :expires_on => 30.days.from_now)
    get "/users/current.xml?key=#{token.plain_value}"
    assert_response :ok
  end

  def test_api_should_reject_expired_token_via_param
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    token.update_column(:expires_on, 1.hour.ago)
    get "/users/current.xml?key=#{token.plain_value}"
    assert_response :unauthorized
  end

  def test_api_should_accept_non_expired_token_via_basic_auth
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api',
                          :expires_on => 30.days.from_now)
    get '/users/current.xml', :headers => credentials(token.plain_value, 'X')
    assert_response :ok
  end

  def test_api_should_reject_expired_token_via_basic_auth
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    token.update_column(:expires_on, 1.hour.ago)
    get '/users/current.xml', :headers => credentials(token.plain_value, 'X')
    assert_response :unauthorized
  end

  def test_api_should_accept_token_without_expires_on
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    assert_nil token.expires_on
    get '/users/current.xml', :headers => {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end
end
