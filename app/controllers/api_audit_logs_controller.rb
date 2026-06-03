# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

class ApiAuditLogsController < ApplicationController
  layout 'admin'
  self.main_menu = false

  before_action :require_admin

  def index
    scope = ApiAuditLog.recent.includes(:user, :token)

    scope = scope.where(user_id: params[:user_id]) if params[:user_id].present?
    scope = scope.where(http_method: params[:http_method]) if params[:http_method].present?
    scope = scope.where("path LIKE ?", "%#{ApiAuditLog.sanitize_sql_like(params[:path_filter])}%") if params[:path_filter].present?
    if params[:date_from].present?
      d = Date.parse(params[:date_from]) rescue nil
      scope = scope.where("created_at >= ?", d.beginning_of_day) if d
    end
    if params[:date_to].present?
      d = Date.parse(params[:date_to]) rescue nil
      scope = scope.where("created_at <= ?", d.end_of_day) if d
    end

    @entry_count = scope.count
    @entry_pages = Paginator.new @entry_count, per_page_option, params['page']
    @entries = scope.limit(@entry_pages.per_page).offset(@entry_pages.offset).to_a

    respond_to do |format|
      format.html
      format.csv do
        csv_limit = 5000
        csv_entries = scope.includes(:user, :token).limit(csv_limit)
        headers['X-Truncated'] = 'true' if @entry_count > csv_limit
        send_data audit_logs_to_csv(csv_entries), filename: "api_audit_logs_#{Date.today}.csv"
      end
    end
  end

  private

  def audit_logs_to_csv(entries)
    require 'csv'
    CSV.generate do |csv|
      csv << %w[timestamp user method path ip status token_name]
      entries.each do |entry|
        csv << [
          entry.created_at.iso8601,
          entry.user&.login,
          entry.http_method,
          entry.path,
          entry.remote_ip,
          entry.response_status,
          entry.token&.name
        ]
      end
    end
  end
end
