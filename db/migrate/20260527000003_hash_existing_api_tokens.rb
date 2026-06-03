# frozen_string_literal: true

class HashExistingApiTokens < ActiveRecord::Migration[7.2]
  class Token < ActiveRecord::Base
    self.table_name = 'tokens'
  end

  def up
    Token.where(action: %w[api pat]).where("LENGTH(value) = 40").find_each do |token|
      token.update_column(:value, hash_token_value(token.value))
    end
  end

  private

  def hash_token_value(plain)
    pepper = begin
      Redmine::Configuration['token_hash_pepper'].presence
    rescue
      nil
    end
    if pepper
      OpenSSL::HMAC.hexdigest('SHA256', pepper, plain)
    else
      Digest::SHA256.hexdigest(plain)
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
          "Cannot reverse SHA256 hashing of API tokens"
  end
end
