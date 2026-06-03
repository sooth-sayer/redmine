# frozen_string_literal: true

namespace :redmine do
  namespace :audit_logs do
    desc "Delete API audit log entries older than N days (default: 90)"
    task :cleanup, [:days] => :environment do |_t, args|
      days = (args[:days] || 90).to_i
      abort "Error: days must be a positive integer" if days <= 0
      count = ApiAuditLog.delete_older_than(days)
      puts "Deleted #{count} audit log entries older than #{days} days."
    end
  end
end
