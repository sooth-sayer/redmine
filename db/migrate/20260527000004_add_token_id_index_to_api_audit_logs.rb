# frozen_string_literal: true

class AddTokenIdIndexToApiAuditLogs < ActiveRecord::Migration[7.2]
  def change
    add_index :api_audit_logs, :token_id
  end
end
