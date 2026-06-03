# frozen_string_literal: true

require_relative '../test_helper'
require 'redmine/middleware/rate_limit_backend'

class RateLimitBackendMemoryTest < ActiveSupport::TestCase
  def setup
    @backend = Redmine::Middleware::RateLimitBackend::Memory.new
  end

  def test_allows_requests_within_limit
    allowed, headers = @backend.increment('key:1', 5)
    assert allowed
    assert_equal '5', headers['X-RateLimit-Limit']
    assert_equal '4', headers['X-RateLimit-Remaining']
  end

  def test_denies_requests_at_limit
    5.times { @backend.increment('key:1', 5) }
    allowed, headers = @backend.increment('key:1', 5)
    assert_not allowed
    assert_equal '0', headers['X-RateLimit-Remaining']
  end

  def test_remaining_decrements_correctly
    _, h1 = @backend.increment('key:1', 3)
    assert_equal '2', h1['X-RateLimit-Remaining']

    _, h2 = @backend.increment('key:1', 3)
    assert_equal '1', h2['X-RateLimit-Remaining']

    _, h3 = @backend.increment('key:1', 3)
    assert_equal '0', h3['X-RateLimit-Remaining']
  end

  def test_separate_keys_are_independent
    3.times { @backend.increment('key:a', 3) }
    allowed_a, _ = @backend.increment('key:a', 3)
    assert_not allowed_a

    allowed_b, _ = @backend.increment('key:b', 3)
    assert allowed_b
  end

  def test_window_expiry_resets_counter
    2.times { @backend.increment('key:1', 2) }
    allowed, _ = @backend.increment('key:1', 2)
    assert_not allowed

    travel 61.seconds do
      allowed, headers = @backend.increment('key:1', 2)
      assert allowed, "Requests should be allowed after window expires"
      assert_equal '1', headers['X-RateLimit-Remaining']
    end
  end

  def test_reset_header_is_valid_timestamp
    _, headers = @backend.increment('key:1', 10)
    reset = headers['X-RateLimit-Reset'].to_i
    assert_operator reset, :>, Time.now.to_i
    assert_operator reset, :<=, (Time.now + 61).to_i
  end

  def test_cleanup_removes_expired_entries
    backend = Redmine::Middleware::RateLimitBackend::Memory.new
    backend.increment('old:key', 100)

    travel (Redmine::Middleware::RateLimitBackend::Memory::CLEANUP_RETENTION + 1).seconds do
      backend.increment('new:key', 100)
    end

    requests = backend.instance_variable_get(:@requests)
    assert_not requests.key?('old:key'), "Expired entries should be cleaned up"
    assert requests.key?('new:key')
  end

  def test_eviction_protects_rate_limited_keys
    backend = Redmine::Middleware::RateLimitBackend::Memory.new

    2.times { backend.increment('target', 2) }
    allowed, _ = backend.increment('target', 2)
    assert_not allowed, "Target should be rate limited"

    stub_max = Redmine::Middleware::RateLimitBackend::Memory::MAX_TRACKED_KEYS
    Redmine::Middleware::RateLimitBackend::Memory.send(:remove_const, :MAX_TRACKED_KEYS)
    Redmine::Middleware::RateLimitBackend::Memory.const_set(:MAX_TRACKED_KEYS, 3)
    begin
      10.times do |i|
        backend.increment("flood:#{i}", 1000)
      end

      requests = backend.instance_variable_get(:@requests)
      assert requests.key?('target'), "Rate-limited key must survive eviction"
    ensure
      Redmine::Middleware::RateLimitBackend::Memory.send(:remove_const, :MAX_TRACKED_KEYS)
      Redmine::Middleware::RateLimitBackend::Memory.const_set(:MAX_TRACKED_KEYS, stub_max)
    end
  end

  def test_thread_safety
    backend = Redmine::Middleware::RateLimitBackend::Memory.new
    results = []
    mutex = Mutex.new

    threads = 10.times.map do
      Thread.new do
        10.times do
          allowed, _ = backend.increment('shared', 20)
          mutex.synchronize { results << allowed }
        end
      end
    end
    threads.each(&:join)

    assert_equal 100, results.size
    ok = results.count(true)
    rejected = results.count(false)
    assert_equal 20, ok, "Exactly 20 should pass"
    assert_equal 80, rejected
  end
end

class RateLimitBackendRedisTest < ActiveSupport::TestCase
  class MockRedis
    attr_reader :eval_calls

    def initialize(responses: nil, should_error: false, error_class: nil)
      @responses = responses || [[1, 1, "1716900000.0"]]
      @call_index = 0
      @should_error = should_error
      @error_class = error_class || redis_base_error
      @eval_calls = []
    end

    def eval(script, keys:, argv:)
      @eval_calls << {script: script, keys: keys, argv: argv}
      raise @error_class, "connection refused" if @should_error

      response = @responses[@call_index] || @responses.last
      @call_index += 1
      response
    end

    private

    def redis_base_error
      if defined?(::Redis::BaseError)
        ::Redis::BaseError
      else
        StandardError
      end
    end
  end

  def setup
    @original_redis = defined?(::Redis) ? ::Redis : nil
    unless defined?(::Redis)
      redis_mod = Module.new
      redis_mod.const_set(:BaseError, Class.new(StandardError))
      Object.const_set(:Redis, redis_mod)
      @created_redis = true
    end
  end

  def teardown
    if @created_redis
      Object.send(:remove_const, :Redis)
    end
  end

  def build_backend_with_mock(mock_redis)
    backend = Redmine::Middleware::RateLimitBackend::Redis.allocate
    backend.instance_variable_set(:@redis, mock_redis)
    backend.instance_variable_set(:@prefix, 'redmine:ratelimit:')
    backend
  end

  def test_increment_allows_when_under_limit
    mock = MockRedis.new(responses: [[1, 1, "#{Time.now.to_f}"]])
    backend = build_backend_with_mock(mock)

    allowed, headers = backend.increment('test:key', 100)
    assert allowed
    assert_equal '100', headers['X-RateLimit-Limit']
    assert_equal '99', headers['X-RateLimit-Remaining']
  end

  def test_increment_denies_when_at_limit
    mock = MockRedis.new(responses: [[0, 100, "#{Time.now.to_f}"]])
    backend = build_backend_with_mock(mock)

    allowed, headers = backend.increment('test:key', 100)
    assert_not allowed
    assert_equal '0', headers['X-RateLimit-Remaining']
  end

  def test_failopen_on_redis_error
    error_class = ::Redis::BaseError
    mock = MockRedis.new(should_error: true, error_class: error_class)
    backend = build_backend_with_mock(mock)

    if defined?(Rails)
      Rails.logger.expects(:error).with(regexp_matches(/Redis error/))
    end

    events = []
    callback = ->(name, *_args) { events << name }
    ActiveSupport::Notifications.subscribed(callback, 'api_rate_limit.redis_error.redmine') do
      allowed, headers = backend.increment('test:key', 100)
      assert allowed, "Should allow request on Redis failure (failopen)"
      assert_equal '100', headers['X-RateLimit-Limit']
      assert_equal '100', headers['X-RateLimit-Remaining']
    end
    assert_equal 1, events.size, "Should instrument Redis error"
  end

  def test_reset_header_uses_oldest_score
    oldest = Time.now.to_f - 30
    mock = MockRedis.new(responses: [[1, 5, "#{oldest}"]])
    backend = build_backend_with_mock(mock)

    _, headers = backend.increment('test:key', 100)
    expected_reset = (oldest + 60).to_i
    assert_equal expected_reset.to_s, headers['X-RateLimit-Reset']
  end

  def test_reset_header_fallback_when_no_oldest
    mock = MockRedis.new(responses: [[1, 1, "0"]])
    backend = build_backend_with_mock(mock)

    _, headers = backend.increment('test:key', 100)
    reset = headers['X-RateLimit-Reset'].to_i
    assert_operator reset, :>, Time.now.to_i
    assert_operator reset, :<=, (Time.now + 61).to_i
  end

  def test_lua_script_receives_correct_arguments
    mock = MockRedis.new(responses: [[1, 1, "#{Time.now.to_f}"]])
    backend = build_backend_with_mock(mock)

    backend.increment('client:abc', 50)

    assert_equal 1, mock.eval_calls.size
    call = mock.eval_calls.first
    assert_equal ['redmine:ratelimit:client:abc'], call[:keys]
    assert_equal 5, call[:argv].size
    assert_equal 50, call[:argv][1].to_i
  end

  def test_deterministic_member_ids_are_unique
    ids = 100.times.map { Redmine::Middleware::RateLimitBackend::Redis.next_member_id }
    assert_equal ids.uniq.size, ids.size, "Member IDs should be unique"
    assert_equal ids.sort, ids, "Member IDs should be monotonically increasing"
  end

  def test_deterministic_member_ids_thread_safe
    ids = []
    mutex = Mutex.new
    threads = 10.times.map do
      Thread.new do
        10.times do
          id = Redmine::Middleware::RateLimitBackend::Redis.next_member_id
          mutex.synchronize { ids << id }
        end
      end
    end
    threads.each(&:join)

    assert_equal 100, ids.size
    assert_equal ids.uniq.size, ids.size, "All member IDs should be unique under concurrency"
  end
end
