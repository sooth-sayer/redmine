# frozen_string_literal: true

require_relative '../test_helper'

class ApiAuditLogsControllerTest < Redmine::ControllerTest
  fixtures :users, :email_addresses, :roles, :members, :member_roles

  def setup
    @request.session[:user_id] = 1
    ApiAuditLog.delete_all
    ApiAuditLog.create!(user_id: 2, path: '/issues.json', http_method: 'GET',
                        remote_ip: '127.0.0.1', response_status: 200,
                        created_at: 1.hour.ago)
    ApiAuditLog.create!(user_id: 1, path: '/projects.json', http_method: 'POST',
                        remote_ip: '10.0.0.1', response_status: 201,
                        created_at: 2.hours.ago)
  end

  def test_index_should_require_admin
    @request.session[:user_id] = 2
    get :index
    assert_response :forbidden
  end

  def test_index_should_render_for_admin
    get :index
    assert_response :success
    assert_select 'table'
  end

  def test_index_should_filter_by_user_id
    get :index, params: {user_id: 2}
    assert_response :success
    assert_select 'table tbody tr', 1
    assert_select 'table tbody tr td', text: '/issues.json'
  end

  def test_index_should_filter_by_http_method
    get :index, params: {http_method: 'POST'}
    assert_response :success
    assert_select 'table tbody tr', 1
    assert_select 'table tbody tr td', text: 'POST'
  end

  def test_index_should_filter_by_path
    get :index, params: {path_filter: 'issues'}
    assert_response :success
    assert_select 'table tbody tr', 1
  end

  def test_index_should_filter_by_date_from
    get :index, params: {date_from: 90.minutes.ago.to_date.to_s}
    assert_response :success
    assert_select 'table'
  end

  def test_index_should_filter_by_date_to
    get :index, params: {date_to: 90.minutes.ago.to_date.to_s}
    assert_response :success
    assert_select 'table'
  end

  def test_index_should_ignore_invalid_date_from
    get :index, params: {date_from: 'not-a-date'}
    assert_response :success
    assert_select 'table tbody tr', 2
  end

  def test_index_csv_export
    get :index, params: {format: 'csv'}
    assert_response :success
    assert_equal 'text/csv', response.media_type
  end

  def test_index_should_ignore_sql_injection_in_date_from
    get :index, params: {date_from: "2026-01-01'; DROP TABLE api_audit_logs; --"}
    assert_response :success
    assert ApiAuditLog.table_exists?
  end

  def test_index_should_ignore_sql_injection_in_date_to
    get :index, params: {date_to: "1 OR 1=1"}
    assert_response :success
  end

  def test_index_should_ignore_sql_injection_in_path_filter
    get :index, params: {path_filter: "' OR '1'='1"}
    assert_response :success
  end

  def test_index_should_handle_empty_filters_gracefully
    get :index, params: {date_from: '', date_to: '', user_id: '', http_method: '', path_filter: ''}
    assert_response :success
    assert_select 'table tbody tr', 2
  end
end
