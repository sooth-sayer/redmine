# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::AuditLogTest < Redmine::ApiTest::Base
  fixtures :users, :members, :member_roles, :roles, :projects

  def test_api_request_should_create_audit_log
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    with_settings :api_audit_log_enabled => '1' do
      assert_difference 'ApiAuditLog.count' do
        get '/users/current.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
      end
    end
    log = ApiAuditLog.last
    assert_equal '/users/current.json', log.path
    assert_equal 'GET', log.http_method
    assert_equal user.id, log.user_id
  end

  def test_api_request_should_not_log_when_disabled
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    with_settings :api_audit_log_enabled => '0' do
      assert_no_difference 'ApiAuditLog.count' do
        get '/users/current.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
      end
    end
  end

  def test_anonymous_api_request_without_auth_should_not_log
    with_settings :api_audit_log_enabled => '1' do
      assert_no_difference 'ApiAuditLog.count' do
        get '/issues.json'
      end
    end
  end

  def test_failed_auth_attempt_should_return_unauthorized
    with_settings :rest_api_enabled => '1', :login_required => '1' do
      get '/users/current.json', :headers => {'X-Redmine-API-Key' => 'invalidkey123456'}
      assert_response :unauthorized
    end
  end

  def test_failed_auth_should_instrument_notification
    events = []
    callback = ->(*args) { events << ActiveSupport::Notifications::Event.new(*args) }
    ActiveSupport::Notifications.subscribed(callback, 'api_auth.failed.redmine') do
      with_settings :rest_api_enabled => '1' do
        get '/users/current.json', :headers => {'X-Redmine-API-Key' => 'invalidkey123456'}
      end
    end
    assert_equal 1, events.size
    assert_equal :not_found, events.first.payload[:reason]
  end

  def test_audit_log_failure_should_not_cause_500
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    with_settings :api_audit_log_enabled => '1' do
      ApiAuditLog.stubs(:create!).raises(ActiveRecord::StatementInvalid.new("DB error"))
      get '/users/current.json', :headers => {'X-Redmine-API-Key' => token.plain_value}
      assert_response :ok
    end
  end

  def test_api_response_should_not_leak_token_value
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    plain = token.plain_value

    get '/users/current.json', :headers => {'X-Redmine-API-Key' => plain}
    assert_response :ok
    assert_not_includes response.body, plain
    assert_not_includes response.body, token.value
  end
end
