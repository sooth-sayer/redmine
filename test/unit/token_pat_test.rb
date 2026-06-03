# frozen_string_literal: true

require_relative '../test_helper'

class TokenPatTest < ActiveSupport::TestCase
  def setup
    User.current = nil
  end

  def test_pat_action_should_be_registered
    assert Token.actions.key?('pat')
    assert_equal 10, Token.actions['pat'][:max_instances]
    assert_nil Token.actions['pat'][:validity_time]
  end

  def test_pat_requires_name
    token = Token.new(user_id: 1, action: 'pat')
    assert_not token.valid?
    assert token.errors[:name].any?
  end

  def test_pat_with_name_should_be_valid
    token = Token.new(user_id: 1, action: 'pat', name: 'CI deploy')
    token.valid?
    assert token.errors[:name].empty?
  end

  def test_pat_should_store_sha256_hash
    token = Token.create!(user_id: 1, action: 'pat', name: 'test key')
    assert_not_nil token.plain_value
    assert_equal Digest::SHA256.hexdigest(token.plain_value), token.value
  end

  def test_find_token_should_find_pat_by_plain_value
    token = Token.create!(user_id: 1, action: 'pat', name: 'my token')
    found = Token.find_token('pat', token.plain_value)
    assert_equal token, found
  end

  def test_find_token_should_not_find_pat_by_hash
    token = Token.create!(user_id: 1, action: 'pat', name: 'my token')
    assert_nil Token.find_token('pat', token.value)
  end

  def test_pat_should_support_scopes
    token = Token.create!(user_id: 1, action: 'pat', name: 'scoped',
                          scopes: 'view_issues')
    assert token.scoped?
    assert_equal [:view_issues], token.scope_list
  end

  def test_pat_should_support_expiration
    token = Token.create!(user_id: 1, action: 'pat', name: 'expiring',
                          expires_on: 30.days.from_now)
    assert_not token.expired?

    token.update_column(:expires_on, 1.hour.ago)
    assert token.expired?
  end

  def test_user_has_many_personal_access_tokens
    user = User.find(2)
    user.personal_access_tokens.delete_all
    assert_equal 0, user.personal_access_tokens.count

    Token.create!(user: user, action: 'pat', name: 'token 1')
    Token.create!(user: user, action: 'pat', name: 'token 2')
    assert_equal 2, user.personal_access_tokens.count
  end

  def test_pat_max_instances_allows_up_to_10
    user = User.find(2)
    user.personal_access_tokens.delete_all

    10.times do |i|
      Token.create!(user: user, action: 'pat', name: "token #{i}")
    end
    assert_equal 10, user.personal_access_tokens.count
  end

  def test_pat_should_not_interfere_with_api_token
    user = User.find(2)
    user.api_token&.destroy
    user.personal_access_tokens.delete_all
    user.reload

    api_token = Token.create!(user: user, action: 'api')
    pat = Token.create!(user: user, action: 'pat', name: 'my pat')

    user.reload
    assert_not_nil user.api_token
    assert_equal 1, user.personal_access_tokens.count
    assert_not_equal api_token.value, pat.value
  end

  def test_pat_plain_value_should_not_be_persisted
    token = Token.create!(user_id: 1, action: 'pat', name: 'show once')
    plain = token.plain_value
    assert_not_nil plain
    fresh = Token.find(token.id)
    assert_nil fresh.plain_value, "plain_value should not be persisted to DB"
  end

  def test_find_token_for_actions_should_raise_on_non_hashed_actions
    assert_raises ArgumentError do
      Token.find_token_for_actions(%w[feeds], 'anything')
    end
  end

  def test_pat_expiration_boundary_just_expired
    token = Token.create!(user_id: 1, action: 'pat', name: 'boundary')
    plain = token.plain_value
    token.update_column(:expires_on, 1.second.ago)
    assert token.reload.expired?
    assert_nil Token.find_token('pat', plain)
  end

  def test_pat_expiration_boundary_not_yet_expired
    travel_to Time.current do
      token = Token.create!(user_id: 1, action: 'pat', name: 'boundary2',
                            expires_on: 1.second.from_now)
      assert_not token.expired?
    end
  end

  def test_pat_with_empty_scopes_should_not_be_scoped
    token = Token.create!(user_id: 1, action: 'pat', name: 'no scopes', scopes: '')
    assert_not token.scoped?
    assert_equal [], token.scope_list
  end

  def test_pat_with_nil_scopes_should_not_be_scoped
    token = Token.create!(user_id: 1, action: 'pat', name: 'nil scopes')
    assert_not token.scoped?
  end

  def test_timing_safe_comparison_used_in_find_token
    token = Token.create!(user_id: 1, action: 'pat', name: 'timing')
    ActiveSupport::SecurityUtils.expects(:secure_compare).at_least_once.returns(true)
    Token.find_token('pat', token.plain_value)
  end

  def test_find_token_for_actions_should_find_api_token
    user = User.find(2)
    user.api_token&.destroy
    token = Token.create!(user: user, action: 'api')
    found = Token.find_token_for_actions(%w[api pat], token.plain_value)
    assert_equal token.id, found.id
  end

  def test_find_token_for_actions_should_find_pat_token
    token = Token.create!(user_id: 1, action: 'pat', name: 'multi-action')
    found = Token.find_token_for_actions(%w[api pat], token.plain_value)
    assert_equal token.id, found.id
  end

  def test_pat_with_invalid_scopes_should_be_invalid
    token = Token.new(user_id: 1, action: 'pat', name: 'bad scopes',
                      scopes: 'nonexistent_permission')
    assert_not token.valid?
    assert token.errors[:scopes].any?
  end

  def test_enforce_max_lifetime_should_set_expires_on_when_setting_positive
    with_settings(:api_token_max_lifetime => '30') do
      token = Token.create!(user_id: 1, action: 'pat', name: 'auto-expire')
      assert_not_nil token.expires_on
      assert_in_delta 30.days.from_now.to_i, token.expires_on.to_i, 5
    end
  end

  def test_enforce_max_lifetime_should_not_override_explicit_expires_on
    with_settings(:api_token_max_lifetime => '90') do
      explicit = 10.days.from_now
      token = Token.create!(user_id: 1, action: 'pat', name: 'explicit',
                            expires_on: explicit)
      assert_in_delta explicit.to_i, token.expires_on.to_i, 5
    end
  end

  def test_enforce_max_lifetime_should_cap_expires_on_beyond_max
    with_settings(:api_token_max_lifetime => '30') do
      token = Token.create!(user_id: 1, action: 'pat', name: 'capped',
                            expires_on: 60.days.from_now)
      assert_in_delta 30.days.from_now.to_i, token.expires_on.to_i, 5,
        "expires_on should be auto-capped to max_lifetime"
    end
  end

  def test_enforce_max_lifetime_should_not_set_expires_on_when_setting_zero
    with_settings(:api_token_max_lifetime => '0') do
      token = Token.create!(user_id: 1, action: 'pat', name: 'no limit')
      assert_nil token.expires_on
    end
  end

  def test_pat_token_created_instrumentation
    events = []
    callback = ->(*args) { events << args }
    ActiveSupport::Notifications.subscribed(callback, 'token.created.redmine') do
      Token.create!(user_id: 1, action: 'pat', name: 'instrumented')
    end
    assert_equal 1, events.size
  end

  def test_destroy_expired_should_remove_expired_pat_tokens
    valid_token = Token.create!(user_id: 1, action: 'pat', name: 'valid',
                                 expires_on: 30.days.from_now)
    expired_token = Token.create!(user_id: 2, action: 'pat', name: 'expired',
                                   expires_on: 1.day.from_now)
    expired_token.update_column(:expires_on, 1.day.ago)

    Token.destroy_expired

    assert Token.exists?(valid_token.id), "Valid token should remain"
    assert_not Token.exists?(expired_token.id), "Expired token should be destroyed"
  end

  def test_destroy_expired_should_not_remove_unexpired_api_tokens
    user = User.find(2)
    user.api_token&.destroy
    token = Token.create!(user: user, action: 'api')

    Token.destroy_expired
    assert Token.exists?(token.id), "Non-expired api token should remain"
  end

  def test_hash_value_uses_hmac_when_pepper_configured
    plain = 'test_token_value'
    pepper = 'my_secret_pepper'

    Redmine::Configuration.stubs(:[]).with('token_hash_pepper').returns(pepper)
    hmac_hash = Token.hash_value(plain)
    expected = OpenSSL::HMAC.hexdigest('SHA256', pepper, plain)
    assert_equal expected, hmac_hash

    Redmine::Configuration.stubs(:[]).with('token_hash_pepper').returns(nil)
    sha_hash = Token.hash_value(plain)
    expected_sha = Digest::SHA256.hexdigest(plain)
    assert_equal expected_sha, sha_hash
  end

  def test_pat_name_length_validation
    token = Token.new(user_id: 1, action: 'pat', name: 'a' * 256)
    assert_not token.valid?
    assert token.errors[:name].any?
  end

  def test_pat_name_max_length_should_be_valid
    token = Token.new(user_id: 1, action: 'pat', name: 'a' * 255)
    token.valid?
    assert token.errors[:name].empty?
  end

  def test_destroy_expired_uses_delete_not_destroy
    Token.delete_all
    token = Token.create!(user_id: 1, action: 'pat', name: 'cb-test',
                          expires_on: 1.day.from_now)
    token.update_column(:expires_on, 1.day.ago)

    assert_difference 'Token.count', -1 do
      Token.destroy_expired
    end
    assert_not Token.exists?(token.id)
  end

  def test_find_token_rejects_sql_injection_in_key
    assert_nil Token.find_token('pat', "' OR 1=1 --")
    assert_nil Token.find_token('api', "'; DROP TABLE tokens; --")
  end

  def test_find_token_rejects_empty_key
    assert_nil Token.find_token('pat', '')
    assert_nil Token.find_token('pat', nil)
  end

  def test_find_token_rejects_key_with_special_characters
    assert_nil Token.find_token('pat', 'abc!@#$%')
    assert_nil Token.find_token('pat', 'abc def')
    assert_nil Token.find_token('pat', "abc\ndef")
  end

  def test_find_token_accepts_valid_hex_key
    token = Token.create!(user_id: 1, action: 'pat', name: 'hex test')
    assert_not_nil Token.find_token('pat', token.plain_value)
    assert token.plain_value.match?(/\A[a-z0-9]+\z/i)
  end

  def test_find_token_for_actions_rejects_sql_injection
    assert_nil Token.find_token_for_actions(%w[api pat], "' OR 1=1 --")
  end

  def test_find_token_for_actions_rejects_empty_key
    assert_nil Token.find_token_for_actions(%w[api pat], '')
    assert_nil Token.find_token_for_actions(%w[api pat], nil)
  end

  def test_find_token_for_actions_returns_nil_for_nonexistent_key
    assert_nil Token.find_token_for_actions(%w[api pat], 'a' * 40)
  end

  def test_find_token_for_actions_does_not_find_expired_token
    token = Token.create!(user_id: 1, action: 'pat', name: 'expired-multi',
                          expires_on: 1.day.from_now)
    plain = token.plain_value
    token.update_column(:expires_on, 1.second.ago)

    assert_nil Token.find_token_for_actions(%w[api pat], plain)
  end

  def test_hash_value_returns_64_char_hex_string
    hash = Token.hash_value('test_token')
    assert_equal 64, hash.length
    assert hash.match?(/\A[0-9a-f]{64}\z/)
  end

  def test_hash_value_is_deterministic
    h1 = Token.hash_value('same_input')
    h2 = Token.hash_value('same_input')
    assert_equal h1, h2
  end

  def test_hash_value_differs_for_different_inputs
    h1 = Token.hash_value('input_a')
    h2 = Token.hash_value('input_b')
    assert_not_equal h1, h2
  end

  def test_scope_list_handles_whitespace
    token = Token.new(scopes: ' view_issues , add_issues ')
    assert_equal [:view_issues, :add_issues], token.scope_list
  end

  def test_scope_list_setter
    token = Token.new
    token.scope_list = [:view_issues, :add_issues]
    assert_equal 'view_issues,add_issues', token.scopes
  end

  def test_scope_list_setter_with_empty_list
    token = Token.new
    token.scope_list = []
    assert_nil token.scopes
  end

  def test_pat_delete_previous_tokens_respects_max_instances
    user = User.find(2)
    user.personal_access_tokens.delete_all

    tokens = 10.times.map { |i| Token.create!(user: user, action: 'pat', name: "t#{i}") }

    new_token = Token.create!(user: user, action: 'pat', name: 'overflow')
    assert_equal 10, user.personal_access_tokens.reload.count
    assert Token.exists?(new_token.id)
    assert_not Token.exists?(tokens.first.id), "Oldest token should be removed"
  end
end
