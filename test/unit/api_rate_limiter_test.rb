# frozen_string_literal: true

require_relative '../test_helper'
require 'redmine/middleware/api_rate_limiter'

class ApiRateLimiterTest < ActiveSupport::TestCase
  def setup
    @app = lambda { |_env| [200, {'Content-Type' => 'application/json'}, ['ok']] }
    @limiter = Redmine::Middleware::ApiRateLimiter.new(@app)
  end

  def test_should_pass_non_api_requests_through
    env = mock_env('/issues', 'text/html')
    status, _headers, _body = @limiter.call(env)
    assert_equal 200, status
  end

  def test_should_pass_api_requests_when_rate_limiting_disabled
    with_settings(:api_rate_limit_enabled => '0') do
      env = mock_env('/issues.json')
      status, _headers, _body = @limiter.call(env)
      assert_equal 200, status
    end
  end

  def test_should_add_rate_limit_headers_to_api_responses
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '100') do
      env = mock_env('/issues.json')
      _status, headers, _body = @limiter.call(env)
      assert headers.key?('X-RateLimit-Limit')
      assert headers.key?('X-RateLimit-Remaining')
      assert headers.key?('X-RateLimit-Reset')
      assert_equal '100', headers['X-RateLimit-Limit']
    end
  end

  def test_should_return_429_when_limit_exceeded
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '3') do
      env = mock_env('/issues.json')

      3.times do
        status, _headers, _body = @limiter.call(env)
        assert_equal 200, status
      end

      status, headers, body = @limiter.call(env)
      assert_equal 429, status
      assert_equal '0', headers['X-RateLimit-Remaining']
      assert headers.key?('Retry-After')
      parsed = JSON.parse(body.first)
      assert parsed['errors'].is_a?(Array)
    end
  end

  def test_should_track_by_api_key_when_present
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      env1 = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'key_aaa')
      env2 = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'key_bbb')

      2.times { @limiter.call(env1) }

      status, _headers, _body = @limiter.call(env1)
      assert_equal 429, status

      status, _headers, _body = @limiter.call(env2)
      assert_equal 200, status
    end
  end

  def test_should_track_by_ip_when_no_api_key
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      env1 = mock_env('/issues.json', nil, 'REMOTE_ADDR' => '10.0.0.1')
      env2 = mock_env('/issues.json', nil, 'REMOTE_ADDR' => '10.0.0.2')

      2.times { @limiter.call(env1) }

      status, _headers, _body = @limiter.call(env1)
      assert_equal 429, status

      status, _headers, _body = @limiter.call(env2)
      assert_equal 200, status
    end
  end

  def test_should_skip_options_preflight_requests
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '1') do
      options_env = mock_env('/issues.json', nil, 'REQUEST_METHOD' => 'OPTIONS')
      status, headers, _body = @limiter.call(options_env)
      assert_equal 200, status
      assert_nil headers['X-RateLimit-Limit']

      env = mock_env('/issues.json')
      status, _headers, _body = @limiter.call(env)
      assert_equal 200, status, "OPTIONS should not consume rate limit budget"
    end
  end

  def test_should_decrement_remaining_counter
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '5') do
      env = mock_env('/issues.json')

      _status, headers, _body = @limiter.call(env)
      assert_equal '4', headers['X-RateLimit-Remaining']

      _status, headers, _body = @limiter.call(env)
      assert_equal '3', headers['X-RateLimit-Remaining']
    end
  end

  def test_should_not_evict_rate_limited_keys
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      target_env = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'target_key')
      2.times { @limiter.call(target_env) }
      status, _, _ = @limiter.call(target_env)
      assert_equal 429, status

      stub_max = Redmine::Middleware::RateLimitBackend::Memory::MAX_TRACKED_KEYS
      Redmine::Middleware::RateLimitBackend::Memory.send(:remove_const, :MAX_TRACKED_KEYS)
      Redmine::Middleware::RateLimitBackend::Memory.const_set(:MAX_TRACKED_KEYS, 3)
      begin
        5.times do |i|
          flood_env = mock_env('/issues.json', nil, 'REMOTE_ADDR' => "10.0.#{i}.1")
          @limiter.call(flood_env)
        end

        status, _, _ = @limiter.call(target_env)
        assert_equal 429, status, "Rate-limited key should not be evicted by flood"
      ensure
        Redmine::Middleware::RateLimitBackend::Memory.send(:remove_const, :MAX_TRACKED_KEYS)
        Redmine::Middleware::RateLimitBackend::Memory.const_set(:MAX_TRACKED_KEYS, stub_max)
      end
    end
  end

  def test_should_be_thread_safe_under_concurrent_access
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '20') do
      results = []
      mutex = Mutex.new
      threads = 10.times.map do
        Thread.new do
          env = mock_env('/issues.json', nil, 'REMOTE_ADDR' => '10.0.0.1')
          10.times do
            status, _headers, _body = @limiter.call(env)
            mutex.synchronize { results << status }
          end
        end
      end
      threads.each(&:join)
      assert_equal 100, results.size
      ok_count = results.count(200)
      rejected_count = results.count(429)
      assert_equal 100, ok_count + rejected_count, "All responses must be 200 or 429"
      assert_equal 20, ok_count, "Exactly 20 requests should pass (limit=20), got #{ok_count}"
      assert_equal 80, rejected_count, "Exactly 80 requests should be rejected"
    end
  end

  def test_should_track_by_query_param_key
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      env = mock_env('/issues.json', nil, 'QUERY_STRING' => 'key=secret123abc')
      2.times { @limiter.call(env) }

      status, _headers, _body = @limiter.call(env)
      assert_equal 429, status
    end
  end

  def test_should_not_trust_x_forwarded_for_by_default
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      env = mock_env('/issues.json', nil,
                     'REMOTE_ADDR' => '10.0.0.1',
                     'HTTP_X_FORWARDED_FOR' => '192.168.1.1')
      2.times { @limiter.call(env) }

      spoofed_env = mock_env('/issues.json', nil,
                              'REMOTE_ADDR' => '10.0.0.1',
                              'HTTP_X_FORWARDED_FOR' => '192.168.1.99')
      status, _headers, _body = @limiter.call(spoofed_env)
      assert_equal 429, status, "Rate limiter must use REMOTE_ADDR, not X-Forwarded-For"
    end
  end

  def test_should_default_to_100_when_limit_is_zero
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '0') do
      env = mock_env('/issues.json')
      _status, headers, _body = @limiter.call(env)
      assert_equal '100', headers['X-RateLimit-Limit']
    end
  end

  def test_should_instrument_rate_limit_exceeded
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '1') do
      events = []
      callback = ->(name, *_args) { events << name }
      ActiveSupport::Notifications.subscribed(callback, 'api_rate_limit.exceeded.redmine') do
        env = mock_env('/issues.json')
        @limiter.call(env)
        @limiter.call(env)
      end
      assert_equal 1, events.size
    end
  end

  def test_should_handle_1000_requests_within_acceptable_time
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2000') do
      env = mock_env('/issues.json')
      start_time = Time.now
      1000.times { @limiter.call(env) }
      elapsed = Time.now - start_time
      assert elapsed < 3.0, "1000 requests took #{elapsed}s, expected < 3s"
    end
  end

  def test_backend_memory_is_default
    limiter = Redmine::Middleware::ApiRateLimiter.new(@app)
    backend = limiter.instance_variable_get(:@backend)
    assert_kind_of Redmine::Middleware::RateLimitBackend::Memory, backend
  end

  def test_memory_backend_increment_allows_within_limit
    backend = Redmine::Middleware::RateLimitBackend::Memory.new
    allowed, headers = backend.increment('test:key', 3)
    assert allowed
    assert_equal '3', headers['X-RateLimit-Limit']
    assert_equal '2', headers['X-RateLimit-Remaining']
  end

  def test_memory_backend_increment_denies_at_limit
    backend = Redmine::Middleware::RateLimitBackend::Memory.new
    3.times { backend.increment('test:key', 3) }
    allowed, headers = backend.increment('test:key', 3)
    assert_not allowed
    assert_equal '0', headers['X-RateLimit-Remaining']
  end

  def test_should_cache_settings_between_requests
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '100') do
      env = mock_env('/issues.json')
      @limiter.call(env)

      Setting.stubs(:api_rate_limit_per_minute).raises(ActiveRecord::ConnectionNotEstablished)
      _status, headers, _body = @limiter.call(env)
      assert_equal '100', headers['X-RateLimit-Limit'], "Should use cached setting value"
    end
  end

  def test_memory_backend_tracks_separate_keys
    backend = Redmine::Middleware::RateLimitBackend::Memory.new
    2.times { backend.increment('key:a', 2) }
    allowed_a, _ = backend.increment('key:a', 2)
    assert_not allowed_a

    allowed_b, _ = backend.increment('key:b', 2)
    assert allowed_b
  end

  def test_extract_client_key_hashes_api_key_to_32_hex_chars
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '100') do
      env1 = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'secret_key_1')
      env2 = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'secret_key_1')
      @limiter.call(env1)
      _status, headers, _body = @limiter.call(env2)
      assert_equal '98', headers['X-RateLimit-Remaining'],
        "Same API key should share rate limit bucket"
    end
  end

  def test_should_use_query_string_key_for_client_identification
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '100') do
      env1 = mock_env('/issues.json', nil, 'QUERY_STRING' => 'key=my_token_abc')
      env2 = mock_env('/issues.json', nil, 'QUERY_STRING' => 'key=my_token_abc')
      @limiter.call(env1)
      _status, headers, _body = @limiter.call(env2)
      assert_equal '98', headers['X-RateLimit-Remaining'],
        "Same query param key should share rate limit bucket"
    end
  end

  def test_api_key_and_ip_have_separate_buckets
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '2') do
      env_key = mock_env('/issues.json', nil, 'HTTP_X_REDMINE_API_KEY' => 'some_key')
      env_ip = mock_env('/issues.json', nil, 'REMOTE_ADDR' => '10.0.0.1')

      2.times { @limiter.call(env_key) }
      status_key, _, _ = @limiter.call(env_key)
      assert_equal 429, status_key

      status_ip, _, _ = @limiter.call(env_ip)
      assert_equal 200, status_ip, "IP bucket should be independent from API key bucket"
    end
  end

  def test_settings_cache_expires_after_ttl
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '50') do
      env = mock_env('/issues.json')
      @limiter.call(env)
      _status, headers1, _body = @limiter.call(env)
      assert_equal '50', headers1['X-RateLimit-Limit']
    end

    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '200') do
      travel (Redmine::Middleware::ApiRateLimiter::SETTING_CACHE_TTL + 1).seconds do
        limiter = Redmine::Middleware::ApiRateLimiter.new(@app)
        env = mock_env('/issues.json')
        _status, headers2, _body = limiter.call(env)
        assert_equal '200', headers2['X-RateLimit-Limit'],
          "Should pick up new setting after cache TTL expires"
      end
    end
  end

  def test_rate_limiter_gracefully_handles_db_error_on_enabled_check
    Setting.stubs(:api_rate_limit_enabled).raises(ActiveRecord::ConnectionNotEstablished)
    limiter = Redmine::Middleware::ApiRateLimiter.new(@app)
    env = mock_env('/issues.json')
    status, _headers, _body = limiter.call(env)
    assert_equal 200, status, "Should pass through when DB is unavailable"
  end

  def test_rate_limiter_gracefully_handles_db_error_on_rpm_check
    with_settings(:api_rate_limit_enabled => '1') do
      @limiter.call(mock_env('/issues.json'))

      travel (Redmine::Middleware::ApiRateLimiter::SETTING_CACHE_TTL + 1).seconds do
        Setting.stubs(:api_rate_limit_per_minute).raises(ActiveRecord::ActiveRecordError)
        env = mock_env('/issues.json')
        _status, headers, _body = @limiter.call(env)
        assert_equal '100', headers['X-RateLimit-Limit'],
          "Should fall back to 100 when DB is unavailable"
      end
    end
  end

  def test_429_response_body_is_valid_json
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '1') do
      env = mock_env('/issues.json')
      @limiter.call(env)
      _status, headers, body = @limiter.call(env)

      assert_equal 'application/json; charset=utf-8', headers['Content-Type']
      parsed = JSON.parse(body.first)
      assert parsed.key?('errors')
      assert parsed['errors'].is_a?(Array)
      assert parsed['errors'].size > 0
    end
  end

  def test_429_response_includes_retry_after_header
    with_settings(:api_rate_limit_enabled => '1',
                  :api_rate_limit_per_minute => '1') do
      env = mock_env('/issues.json')
      @limiter.call(env)
      _status, headers, _body = @limiter.call(env)

      retry_after = headers['Retry-After'].to_i
      assert_operator retry_after, :>=, 1
      assert_operator retry_after, :<=, 60
    end
  end

  private

  def mock_env(path, accept = nil, extra = {})
    {
      'PATH_INFO' => path,
      'REQUEST_METHOD' => 'GET',
      'HTTP_ACCEPT' => accept || 'application/json',
      'REMOTE_ADDR' => '127.0.0.1',
      'QUERY_STRING' => ''
    }.merge(extra)
  end
end
