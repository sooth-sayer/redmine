# frozen_string_literal: true

require_relative 'api_request_detector'

module Redmine
  module Middleware
    class ApiCors
      include ApiRequestDetector
      def initialize(app)
        @app = app
      end

      def call(env)
        return @app.call(env) unless api_request?(env)

        origins = allowed_origins
        return @app.call(env) if origins.empty?

        request_origin = env['HTTP_ORIGIN'].to_s

        if env['REQUEST_METHOD'] == 'OPTIONS'
          return preflight_response(request_origin, origins)
        end

        status, headers, body = @app.call(env)
        add_cors_headers(headers, request_origin, origins)
        [status, headers, body]
      end

      private

      def allowed_origins
        raw = Setting.api_cors_origins.to_s.strip
        return [] if raw.blank?

        origins = raw.split(/[\r\n]+/).map(&:strip).reject(&:blank?)
        if origins.include?('*') && defined?(Rails) && !@wildcard_warned
          @wildcard_warned = true
          Rails.logger.warn("CORS: wildcard '*' origin is configured. This allows any website to make API requests. Consider restricting to specific origins in production.")
        end
        origins
      rescue ActiveRecord::ActiveRecordError, ActiveRecord::ConnectionNotEstablished
        []
      end

      def origin_allowed?(request_origin, origins)
        return false if request_origin.blank?

        origins.include?('*') || origins.include?(request_origin)
      end

      def preflight_response(request_origin, origins)
        headers = {
          'Content-Type' => 'text/plain'
        }
        if origin_allowed?(request_origin, origins)
          headers['Access-Control-Allow-Origin'] = origins.include?('*') ? '*' : request_origin
          headers['Access-Control-Allow-Methods'] = 'GET, POST, PUT, PATCH, DELETE, OPTIONS'
          headers['Access-Control-Allow-Headers'] = 'X-Redmine-API-Key, Content-Type, Authorization'
          headers['Access-Control-Max-Age'] = '86400'
          append_vary(headers, 'Origin') unless origins.include?('*')
        end
        [204, headers, []]
      end

      def add_cors_headers(headers, request_origin, origins)
        return unless origin_allowed?(request_origin, origins)

        headers['Access-Control-Allow-Origin'] = origins.include?('*') ? '*' : request_origin
        headers['Access-Control-Expose-Headers'] = 'X-RateLimit-Limit, X-RateLimit-Remaining, X-RateLimit-Reset'
        append_vary(headers, 'Origin') unless origins.include?('*')
      end

      def append_vary(headers, value)
        existing = headers['Vary']
        headers['Vary'] = existing.present? ? "#{existing}, #{value}" : value
      end
    end
  end
end
