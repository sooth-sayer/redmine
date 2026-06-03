# frozen_string_literal: true

require_relative '../test_helper'
require 'rake'

class TokensRakeTest < ActiveSupport::TestCase
  def setup
    @rake = Rake::Application.new
    Rake.application = @rake
    Rake::Task.define_task(:environment)
    load File.join(Rails.root, 'lib', 'tasks', 'tokens.rake')
  end

  def teardown
    Rake.application = nil
  end

  def test_hash_existing_should_hash_plaintext_api_tokens
    token = Token.create!(:user_id => 1, :action => 'api')
    plain = token.plain_value
    hashed = Token.hash_value(plain)

    # Simulate a legacy plaintext token (40-char hex)
    legacy_plain = SecureRandom.hex(20)
    token.update_column(:value, legacy_plain)
    assert_equal 40, token.reload.value.length

    Rake::Task['redmine:tokens:hash_existing'].invoke

    token.reload
    assert_equal Token.hash_value(legacy_plain), token.value
    assert_equal 64, token.value.length
  end

  def test_hash_existing_should_be_idempotent
    token = Token.create!(:user_id => 1, :action => 'api')

    legacy_plain = SecureRandom.hex(20)
    token.update_column(:value, legacy_plain)
    expected_hash = Token.hash_value(legacy_plain)

    Rake::Task['redmine:tokens:hash_existing'].invoke
    token.reload
    assert_equal expected_hash, token.value

    Rake::Task['redmine:tokens:hash_existing'].reenable
    Rake::Task['redmine:tokens:hash_existing'].invoke
    token.reload
    assert_equal expected_hash, token.value, "Running hash_existing twice should not double-hash"
  end
end
