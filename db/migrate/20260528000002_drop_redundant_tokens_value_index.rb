# frozen_string_literal: true

class DropRedundantTokensValueIndex < ActiveRecord::Migration[7.2]
  def up
    remove_index :tokens, name: 'tokens_value' if index_exists?(:tokens, :value, name: 'tokens_value')
  end

  def down
    add_index :tokens, :value, unique: true, name: 'tokens_value' unless index_exists?(:tokens, :value, name: 'tokens_value')
  end
end
