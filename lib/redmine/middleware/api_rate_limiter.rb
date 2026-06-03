# frozen_string_literal: true

require_relative 'api_request_detector'
require_relative 'rate_limit_backend'

module Redmine
  module Middleware
    class ApiRateLimiter
      include ApiRequestDetector

      def initialize(app)
        @app = app
        @backend = build_backend
      end

      def call(env)
        return @app.call(env) unless api_request?(env) && rate_limiting_enabled?
        return @app.call(env) if env['REQUEST_METHOD'] == 'OPTIONS'

        client_key = extract_client_key(env)
        limit = requests_per_minute

        allowed, headers = @backend.increment(client_key, limit)

        unless allowed
          ActiveSupport::Notifications.instrument('api_rate_limit.exceeded.redmine', client_key: client_key) if defined?(ActiveSupport::Notifications)
          body = { errors: [::I18n.t(:notice_api_rate_limited)] }
          retry_after = [headers['X-RateLimit-Reset'].to_i - Time.now.to_i, 1].max
          return [
            429,
            headers.merge(
              'Content-Type' => 'application/json; charset=utf-8',
              'Retry-After' => retry_after.to_s
            ),
            [body.to_json]
          ]
        end

        status, response_headers, body = @app.call(env)
        [status, response_headers.merge(headers), body]
      end

      private

      def build_backend
        if ENV['REDMINE_RATE_LIMIT_BACKEND'] == 'redis'
          RateLimitBackend::Redis.new(redis_url: ENV['REDMINE_RATE_LIMIT_REDIS_URL'])
        else
          RateLimitBackend::Memory.new
        end
      end

      SETTING_CACHE_TTL = 30

      # Per-process rate limiting (Memory backend): each Puma/Passenger worker has its own counter.
      # Effective limit = configured_limit * num_workers.
      # Redis backend shares state across all workers.
      def rate_limiting_enabled?
        cached_setting(:enabled) { Setting.api_rate_limit_enabled.to_i > 0 }
      rescue ActiveRecord::ActiveRecordError, ActiveRecord::ConnectionNotEstablished => e
        Rails.logger.warn("RateLimiter: failed to read setting: #{e.message}") if defined?(Rails)
        false
      end

      def requests_per_minute
        cached_setting(:rpm) do
          limit = Setting.api_rate_limit_per_minute.to_i
          limit > 0 ? limit : 100
        end
      rescue ActiveRecord::ActiveRecordError, ActiveRecord::ConnectionNotEstablished => e
        Rails.logger.warn("RateLimiter: failed to read setting: #{e.message}") if defined?(Rails)
        100
      end

      def cached_setting(key)
        @setting_cache ||= {}
        entry = @setting_cache[key]
        if entry && (Time.now - entry[:at]) < SETTING_CACHE_TTL
          return entry[:value]
        end

        value = yield
        @setting_cache[key] = {value: value, at: Time.now}
        value
      end

      def extract_client_key(env)
        key = env['HTTP_X_REDMINE_API_KEY']
        key ||= Rack::Utils.parse_query(env['QUERY_STRING'])['key']

        if key.present?
          "token:#{Digest::SHA256.hexdigest(key)[0..31]}"
        else
          "ip:#{env['REMOTE_ADDR']}"
        end
      end
    end
  end
end
