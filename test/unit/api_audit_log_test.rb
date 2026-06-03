# frozen_string_literal: true

require_relative '../test_helper'

class ApiAuditLogTest < ActiveSupport::TestCase
  def test_should_create_valid_audit_log
    log = ApiAuditLog.create!(
      user_id: 1,
      path: '/issues.json',
      http_method: 'GET',
      remote_ip: '127.0.0.1',
      response_status: 200,
      created_at: Time.now
    )
    assert log.persisted?
  end

  def test_should_require_path
    log = ApiAuditLog.new(http_method: 'GET')
    assert_not log.valid?
    assert log.errors[:path].any?
  end

  def test_should_require_http_method
    log = ApiAuditLog.new(path: '/issues.json')
    assert_not log.valid?
    assert log.errors[:http_method].any?
  end

  def test_destroy_older_than_should_delete_old_entries
    ApiAuditLog.delete_all

    old = ApiAuditLog.create!(path: '/old.json', http_method: 'GET',
                              remote_ip: '1.2.3.4', response_status: 200,
                              created_at: 31.days.ago)
    recent = ApiAuditLog.create!(path: '/new.json', http_method: 'GET',
                                 remote_ip: '1.2.3.4', response_status: 200,
                                 created_at: 1.day.ago)

    ApiAuditLog.delete_older_than(30)

    assert_not ApiAuditLog.exists?(old.id)
    assert ApiAuditLog.exists?(recent.id)
  end

  def test_recent_scope_orders_by_created_at_desc
    ApiAuditLog.delete_all

    l1 = ApiAuditLog.create!(path: '/a.json', http_method: 'GET',
                              remote_ip: '1.2.3.4', response_status: 200,
                              created_at: 2.hours.ago)
    l2 = ApiAuditLog.create!(path: '/b.json', http_method: 'GET',
                              remote_ip: '1.2.3.4', response_status: 200,
                              created_at: 1.hour.ago)

    assert_equal l2, ApiAuditLog.recent.first
  end

  def test_delete_older_than_with_no_matching_records
    ApiAuditLog.delete_all
    ApiAuditLog.create!(path: '/keep.json', http_method: 'GET',
                         remote_ip: '1.2.3.4', response_status: 200,
                         created_at: 1.day.ago)
    deleted = ApiAuditLog.delete_older_than(30)
    assert_equal 0, deleted
    assert_equal 1, ApiAuditLog.count
  end

  def test_delete_older_than_should_handle_large_batches
    ApiAuditLog.delete_all
    25.times do |i|
      ApiAuditLog.create!(path: "/batch#{i}.json", http_method: 'GET',
                           remote_ip: '1.2.3.4', response_status: 200,
                           created_at: 100.days.ago)
    end
    recent = ApiAuditLog.create!(path: '/keep.json', http_method: 'GET',
                                  remote_ip: '1.2.3.4', response_status: 200,
                                  created_at: 1.day.ago)

    deleted = ApiAuditLog.delete_older_than(30)
    assert_equal 25, deleted
    assert ApiAuditLog.exists?(recent.id)
  end

  def test_delete_older_than_should_return_zero_for_empty_table
    ApiAuditLog.delete_all
    deleted = ApiAuditLog.delete_older_than(30)
    assert_equal 0, deleted
  end

  def test_user_is_optional
    log = ApiAuditLog.create!(path: '/anon.json', http_method: 'GET',
                               remote_ip: '1.2.3.4', response_status: 401)
    assert log.persisted?
    assert_nil log.user_id
  end

  def test_token_is_optional
    log = ApiAuditLog.create!(path: '/notoken.json', http_method: 'POST',
                               remote_ip: '1.2.3.4', response_status: 200)
    assert log.persisted?
    assert_nil log.token_id
  end

  def test_delete_older_than_returns_total_count
    ApiAuditLog.delete_all
    10.times do |i|
      ApiAuditLog.create!(path: "/count#{i}.json", http_method: 'GET',
                           remote_ip: '1.2.3.4', response_status: 200,
                           created_at: 60.days.ago)
    end
    deleted = ApiAuditLog.delete_older_than(30)
    assert_equal 10, deleted
  end
end
