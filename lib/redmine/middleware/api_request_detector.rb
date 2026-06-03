# frozen_string_literal: true

module Redmine
  module Middleware
    module ApiRequestDetector
      def api_request?(env)
        path = env['PATH_INFO'].to_s
        path.end_with?('.json', '.xml') ||
          env['HTTP_ACCEPT']&.match?(%r{application/(json|xml)})
      end
    end
  end
end
