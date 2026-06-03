# frozen_string_literal: true

class AddExpirationAndScopesToTokens < ActiveRecord::Migration[7.2]
  def change
    add_column :tokens, :expires_on, :datetime, null: true
    add_column :tokens, :scopes, :text, null: true
    add_index :tokens, :expires_on
  end
end
