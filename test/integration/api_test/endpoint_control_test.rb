# frozen_string_literal: true

require_relative '../../test_helper'

class Redmine::ApiTest::EndpointControlTest < Redmine::ApiTest::Base
  def teardown
    User.current = nil
    super
  end

  def test_disabled_controller_should_return_403
    user = User.find(2)
    token = Token.create!(user: user, action: 'api')

    with_settings(api_disabled_controllers: ['issues']) do
      get '/issues.json', headers: {'X-Redmine-API-Key' => token.plain_value}
      assert_response :forbidden
    end
  end

  def test_enabled_controller_should_work_normally
    user = User.find(2)
    token = Token.create!(user: user, action: 'api')

    with_settings(api_disabled_controllers: ['users']) do
      get '/issues.json', headers: {'X-Redmine-API-Key' => token.plain_value}
      assert_response :ok
    end
  end

  def test_empty_disabled_list_should_allow_all
    user = User.find(2)
    token = Token.create!(user: user, action: 'api')

    with_settings(api_disabled_controllers: []) do
      get '/issues.json', headers: {'X-Redmine-API-Key' => token.plain_value}
      assert_response :ok
    end
  end
end
