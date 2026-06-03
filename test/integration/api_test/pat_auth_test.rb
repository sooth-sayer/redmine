# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::PatAuthTest < Redmine::ApiTest::Base
  def teardown
    User.current = nil
    super
  end

  def test_pat_should_authenticate_api_request_via_header
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'ci')
    get '/users/current.json', headers: {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end

  def test_pat_should_authenticate_api_request_via_basic_auth
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'ci')
    get '/users/current.json', headers: credentials(token.plain_value, 'X')
    assert_response :ok
  end

  def test_pat_should_update_last_used_on
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'track me')
    assert_nil token.last_used_on
    get '/users/current.json', headers: {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
    token.reload
    assert_not_nil token.last_used_on
  end

  def test_expired_pat_should_be_rejected
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'expired')
    plain = token.plain_value
    travel_to 2.hours.from_now do
      token.update_column(:expires_on, 1.hour.ago)
      get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
      assert_response :unauthorized
    end
  end

  def test_scoped_pat_should_limit_permissions
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'read only',
                          scopes: 'view_issues')
    get '/issues.json', headers: {'X-Redmine-API-Key' => token.plain_value}
    assert_response :ok
  end

  def test_scoped_pat_should_deny_actions_outside_scope
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'read only',
                          scopes: 'view_issues')
    post '/issues.json',
         params: {issue: {project_id: 1, tracker_id: 1, subject: 'Denied'}},
         headers: {'X-Redmine-API-Key' => token.plain_value}
    assert_response :forbidden
  end

  def test_last_used_on_should_not_update_within_one_minute
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'throttle test')
    plain = token.plain_value
    freeze_time = Time.current
    travel_to freeze_time do
      token.update_column(:last_used_on, freeze_time - 30.seconds)
      saved_time = token.reload.last_used_on

      get '/users/current.json', headers: {'X-Redmine-API-Key' => plain}
      assert_response :ok
      token.reload
      assert_equal saved_time.to_i, token.last_used_on.to_i
    end
  end

  def test_audit_log_should_record_token_id
    user = User.find(2)
    token = Token.create!(user: user, action: 'pat', name: 'audit track')
    with_settings :api_audit_log_enabled => '1' do
      get '/users/current.json', headers: {'X-Redmine-API-Key' => token.plain_value}
    end
    log = ApiAuditLog.last
    assert_equal token.id, log.token_id
  end
end
