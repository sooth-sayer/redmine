# frozen_string_literal: true

class AddCompositeIndexToTokens < ActiveRecord::Migration[7.2]
  def change
    add_index :tokens, [:action, :value], unique: true, name: 'index_tokens_on_action_and_value'
  end
end
