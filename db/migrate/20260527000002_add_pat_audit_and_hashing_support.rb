# frozen_string_literal: true

class AddPatAuditAndHashingSupport < ActiveRecord::Migration[7.2]
  def up
    add_column :tokens, :name, :string, null: true
    add_column :tokens, :last_used_on, :datetime, null: true
    change_column :tokens, :value, :string, limit: 64, default: "", null: false

    create_table :api_audit_logs do |t|
      t.integer :user_id
      t.integer :token_id
      t.string  :path, limit: 255
      t.string  :http_method, limit: 10
      t.string  :remote_ip, limit: 45
      t.integer :response_status
      t.datetime :created_at, null: false
    end

    add_index :api_audit_logs, :user_id
    add_index :api_audit_logs, :created_at
  end

  def down
    remove_index :api_audit_logs, :created_at
    remove_index :api_audit_logs, :user_id
    drop_table :api_audit_logs
    change_column :tokens, :value, :string, limit: 40, default: "", null: false
    remove_column :tokens, :last_used_on
    remove_column :tokens, :name
  end
end
