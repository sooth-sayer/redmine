# frozen_string_literal: true

module Redmine
  module Middleware
    module RateLimitBackend
      class Memory
        MAX_TRACKED_KEYS = 10_000
        WINDOW_SECONDS = 60
        CLEANUP_RETENTION = WINDOW_SECONDS * 2

        def initialize
          @mutex = Mutex.new
          @requests = {}
          @last_cleanup = Time.now
        end

        def increment(client_key, limit)
          now = Time.now
          window_start = now - WINDOW_SECONDS

          @mutex.synchronize do
            cleanup_old_entries(now, limit) if now - @last_cleanup > WINDOW_SECONDS

            @requests[client_key] ||= []
            @requests[client_key].reject! { |t| t < window_start }
            count = @requests[client_key].size
            remaining = [limit - count, 0].max

            reset_at = @requests[client_key].first ? (@requests[client_key].first + WINDOW_SECONDS).to_i : (now + WINDOW_SECONDS).to_i
            headers = rate_limit_headers(limit, remaining, reset_at)

            if count >= limit
              [false, headers]
            else
              @requests[client_key] << now
              headers['X-RateLimit-Remaining'] = (remaining - 1).to_s
              [true, headers]
            end
          end
        end

        private

        def rate_limit_headers(limit, remaining, reset_at)
          {
            'X-RateLimit-Limit' => limit.to_s,
            'X-RateLimit-Remaining' => remaining.to_s,
            'X-RateLimit-Reset' => reset_at.to_s
          }
        end

        def cleanup_old_entries(now, limit)
          cutoff = now - CLEANUP_RETENTION
          window_start = now - WINDOW_SECONDS
          @requests.each do |_key, times|
            times.reject! { |t| t < cutoff }
          end
          @requests.delete_if { |_, times| times.empty? }
          if @requests.size > MAX_TRACKED_KEYS
            evictable = @requests.keys.reject { |k| @requests[k].count { |t| t >= window_start } >= limit }
            oldest_keys = evictable.sort_by { |k| @requests[k].last || 0 }.first(@requests.size - MAX_TRACKED_KEYS)
            oldest_keys.each { |k| @requests.delete(k) }
          end
          @last_cleanup = now
        end
      end

      class Redis
        WINDOW_SECONDS = 60
        @member_counter = 0
        @counter_mutex = Mutex.new

        def self.next_member_id
          @counter_mutex.synchronize { @member_counter += 1 }
        end

        # Atomic Lua script: cleanup + count + conditional add in a single eval.
        # Returns [count_after, oldest_score] where count_after includes the new
        # entry if added. If count was already >= limit, no entry is added and
        # count_after == current count.
        # Returns {allowed (0/1), count_after, oldest_score_str}.
        # allowed=1 means entry was added; allowed=0 means rejected.
        LUA_INCREMENT = <<~LUA
          local key = KEYS[1]
          local window_start = tonumber(ARGV[1])
          local limit = tonumber(ARGV[2])
          local now_score = tonumber(ARGV[3])
          local member = ARGV[4]
          local ttl = tonumber(ARGV[5])

          redis.call('zremrangebyscore', key, '-inf', window_start)
          local count = redis.call('zcard', key)
          local allowed = 0

          if count < limit then
            redis.call('zadd', key, now_score, member)
            redis.call('expire', key, ttl)
            count = count + 1
            allowed = 1
          end

          local oldest = redis.call('zrange', key, 0, 0, 'WITHSCORES')
          local oldest_score = 0
          if #oldest >= 2 then
            oldest_score = tonumber(oldest[2])
          end

          return {allowed, count, tostring(oldest_score)}
        LUA

        def initialize(redis_url: nil)
          require 'redis'
          @redis = ::Redis.new(url: redis_url || ENV['REDIS_URL'] || 'redis://localhost:6379/1')
          @prefix = 'redmine:ratelimit:'
        end

        def increment(client_key, limit)
          now = Time.now
          key = "#{@prefix}#{client_key}"
          window_start = (now - WINDOW_SECONDS).to_f
          member = "#{now.to_f}:#{self.class.next_member_id}"

          allowed_flag, count_after, oldest_score_str = @redis.eval(
            LUA_INCREMENT,
            keys: [key],
            argv: [window_start, limit, now.to_f, member, WINDOW_SECONDS * 2]
          )

          oldest_score = oldest_score_str.to_f
          reset_at = oldest_score > 0 ? (oldest_score + WINDOW_SECONDS).to_i : (now + WINDOW_SECONDS).to_i
          allowed = allowed_flag == 1
          remaining = [limit - count_after, 0].max

          headers = rate_limit_headers(limit, remaining, reset_at)
          [allowed, headers]
        rescue ::Redis::BaseError => e
          Rails.logger.error("RateLimiter Redis error: #{e.class} — #{e.message}") if defined?(Rails)
          ActiveSupport::Notifications.instrument('api_rate_limit.redis_error.redmine', error: e.class.name) if defined?(ActiveSupport::Notifications)
          [true, rate_limit_headers(limit, limit, (Time.now + WINDOW_SECONDS).to_i)]
        end

        private

        def rate_limit_headers(limit, remaining, reset_at)
          {
            'X-RateLimit-Limit' => limit.to_s,
            'X-RateLimit-Remaining' => remaining.to_s,
            'X-RateLimit-Reset' => reset_at.to_s
          }
        end
      end
    end
  end
end
