# frozen_string_literal: true

namespace :redmine do
  namespace :tokens do
    desc "Migrate existing plaintext token values to SHA256 hashes"
    task :hash_existing => :environment do
      # Plaintext tokens are 40 hex chars (Redmine::Utils.random_hex(20));
      # SHA256 hashes are 64 hex chars. LENGTH=40 discriminates the two.
      count = 0
      Token.where(action: Token::HASHED_ACTIONS).where("LENGTH(value) = 40").find_each do |token|
        hashed = Token.hash_value(token.value)
        token.update_column(:value, hashed)
        count += 1
      end
      puts "Hashed #{count} tokens."
    end

    desc "Clean up PAT tokens with stale scopes (referencing removed permissions)"
    task :cleanup_stale_scopes => :environment do
      available = Redmine::AccessControl.permissions.map(&:name).map(&:to_s)
      cleaned = 0
      Token.where(action: 'pat').where.not(scopes: [nil, '']).find_each do |token|
        token_scopes = token.scopes.split(',').map(&:strip)
        stale = token_scopes - available
        if stale.any?
          valid_scopes = token_scopes - stale
          token.update_column(:scopes, valid_scopes.present? ? valid_scopes.join(',') : nil)
          cleaned += 1
          puts "Token ##{token.id} (#{token.name}): removed stale scopes: #{stale.join(', ')}"
        end
      end
      puts "Cleaned #{cleaned} tokens with stale scopes."
    end
  end
end
