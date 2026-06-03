# frozen_string_literal: true

require_relative '../test_helper'
require 'redmine/middleware/api_cors'

class ApiCorsTest < ActiveSupport::TestCase
  def setup
    @app = lambda { |_env| [200, {'Content-Type' => 'application/json'}, ['ok']] }
    @cors = Redmine::Middleware::ApiCors.new(@app)
  end

  def test_should_pass_non_api_requests_through
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues', 'text/html')
      status, headers, _body = @cors.call(env)
      assert_equal 200, status
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_pass_through_when_no_origins_configured
    with_settings(api_cors_origins: '') do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      status, headers, _body = @cors.call(env)
      assert_equal 200, status
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_add_cors_headers_for_allowed_origin
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      status, headers, _body = @cors.call(env)
      assert_equal 200, status
      assert_equal 'https://example.com', headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_not_add_cors_headers_for_disallowed_origin
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://evil.com')
      status, headers, _body = @cors.call(env)
      assert_equal 200, status
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_handle_wildcard_origin
    with_settings(api_cors_origins: "*") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://anything.com')
      status, headers, _body = @cors.call(env)
      assert_equal 200, status
      assert_equal '*', headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_handle_preflight_options_request
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil,
                     'HTTP_ORIGIN' => 'https://example.com',
                     'REQUEST_METHOD' => 'OPTIONS')
      status, headers, _body = @cors.call(env)
      assert_equal 204, status
      assert_equal 'https://example.com', headers['Access-Control-Allow-Origin']
      assert headers['Access-Control-Allow-Methods'].include?('GET')
      assert headers['Access-Control-Allow-Headers'].include?('X-Redmine-API-Key')
    end
  end

  def test_should_reject_preflight_for_disallowed_origin
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil,
                     'HTTP_ORIGIN' => 'https://evil.com',
                     'REQUEST_METHOD' => 'OPTIONS')
      status, headers, _body = @cors.call(env)
      assert_equal 204, status
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_set_vary_origin_for_specific_origin
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = @cors.call(env)
      assert_equal 'Origin', headers['Vary']
    end
  end

  def test_should_not_set_vary_origin_for_wildcard
    with_settings(api_cors_origins: "*") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = @cors.call(env)
      assert_nil headers['Vary']
    end
  end

  def test_should_append_vary_origin_to_existing_vary_header
    app = lambda { |_env| [200, {'Content-Type' => 'application/json', 'Vary' => 'Accept-Encoding'}, ['ok']] }
    cors = Redmine::Middleware::ApiCors.new(app)
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = cors.call(env)
      assert_equal 'Accept-Encoding, Origin', headers['Vary']
    end
  end

  def test_should_allow_multiple_configured_origins
    with_settings(api_cors_origins: "https://app.example.com\nhttps://admin.example.com") do
      env1 = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://app.example.com')
      _status, headers1, _body = @cors.call(env1)
      assert_equal 'https://app.example.com', headers1['Access-Control-Allow-Origin']

      env2 = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://admin.example.com')
      _status, headers2, _body = @cors.call(env2)
      assert_equal 'https://admin.example.com', headers2['Access-Control-Allow-Origin']

      env3 = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://evil.com')
      _status, headers3, _body = @cors.call(env3)
      assert_nil headers3['Access-Control-Allow-Origin']
    end
  end

  def test_should_detect_api_request_by_accept_header
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues', 'application/json', 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = @cors.call(env)
      assert_equal 'https://example.com', headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_add_cors_headers_on_error_responses
    error_app = lambda { |_env| [401, {'Content-Type' => 'application/json'}, ['unauthorized']] }
    cors = Redmine::Middleware::ApiCors.new(error_app)
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      status, headers, _body = cors.call(env)
      assert_equal 401, status
      assert_equal 'https://example.com', headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_add_cors_headers_on_403_response
    forbidden_app = lambda { |_env| [403, {'Content-Type' => 'application/json'}, ['forbidden']] }
    cors = Redmine::Middleware::ApiCors.new(forbidden_app)
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      status, headers, _body = cors.call(env)
      assert_equal 403, status
      assert_equal 'https://example.com', headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_reject_subdomain_injection_origin
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com.evil.com')
      _status, headers, _body = @cors.call(env)
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_wildcard_origin_should_log_warning
    Rails.logger.expects(:warn).with(regexp_matches(/wildcard/i))
    with_settings(api_cors_origins: "*") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      @cors.call(env)
    end
  end

  def test_should_not_add_any_cors_headers_when_origins_empty
    with_settings(api_cors_origins: '') do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = @cors.call(env)
      assert_nil headers['Access-Control-Allow-Origin']
      assert_nil headers['Access-Control-Expose-Headers']
      assert_nil headers['Vary']
    end
  end

  def test_should_expose_rate_limit_headers
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
      _status, headers, _body = @cors.call(env)
      expose = headers['Access-Control-Expose-Headers']
      assert_not_nil expose
      assert_includes expose, 'X-RateLimit-Limit'
      assert_includes expose, 'X-RateLimit-Remaining'
      assert_includes expose, 'X-RateLimit-Reset'
    end
  end

  def test_preflight_should_include_max_age
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil,
                     'HTTP_ORIGIN' => 'https://example.com',
                     'REQUEST_METHOD' => 'OPTIONS')
      _status, headers, _body = @cors.call(env)
      assert_equal '86400', headers['Access-Control-Max-Age']
    end
  end

  def test_should_return_empty_origins_on_db_error
    Setting.stubs(:api_cors_origins).raises(ActiveRecord::ConnectionNotEstablished.new("DB down"))
    env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
    status, headers, _body = @cors.call(env)
    assert_equal 200, status
    assert_nil headers['Access-Control-Allow-Origin'],
      "Should not add CORS headers when DB is unavailable"
  end

  def test_should_handle_activerecord_error_in_origins
    Setting.stubs(:api_cors_origins).raises(ActiveRecord::ActiveRecordError.new("statement invalid"))
    env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => 'https://example.com')
    status, headers, _body = @cors.call(env)
    assert_equal 200, status
    assert_nil headers['Access-Control-Allow-Origin']
  end

  def test_should_handle_blank_origin_header
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil, 'HTTP_ORIGIN' => '')
      _status, headers, _body = @cors.call(env)
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  def test_should_handle_nil_origin_header
    with_settings(api_cors_origins: "https://example.com") do
      env = mock_env('/issues.json', nil)
      _status, headers, _body = @cors.call(env)
      assert_nil headers['Access-Control-Allow-Origin']
    end
  end

  private

  def mock_env(path, accept = nil, extra = {})
    {
      'PATH_INFO' => path,
      'REQUEST_METHOD' => extra.delete('REQUEST_METHOD') || 'GET',
      'HTTP_ACCEPT' => accept || 'application/json',
      'REMOTE_ADDR' => '127.0.0.1',
      'QUERY_STRING' => ''
    }.merge(extra)
  end
end
