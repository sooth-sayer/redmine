# frozen_string_literal: true

require_relative '../test_helper'

class TokenExpirationTest < ActiveSupport::TestCase
  def setup
    User.current = nil
  end

  def test_api_token_without_expires_on_should_not_be_expired
    token = Token.create!(:user_id => 1, :action => 'api')
    assert_not token.expired?
  end

  def test_api_token_with_future_expires_on_should_not_be_expired
    token = Token.create!(:user_id => 1, :action => 'api',
                          :expires_on => 30.days.from_now)
    assert_not token.expired?
  end

  def test_api_token_with_past_expires_on_should_be_expired
    token = Token.create!(:user_id => 1, :action => 'api')
    token.update_column(:expires_on, 1.day.ago)
    assert token.expired?
  end

  def test_find_token_should_reject_expired_api_token
    token = Token.create!(:user_id => 1, :action => 'api')
    token.update_column(:expires_on, 1.hour.ago)
    assert_nil Token.find_token('api', token.plain_value)
  end

  def test_find_token_should_accept_non_expired_api_token
    token = Token.create!(:user_id => 1, :action => 'api',
                          :expires_on => 30.days.from_now)
    assert_equal token, Token.find_token('api', token.plain_value)
  end

  def test_find_active_user_should_reject_expired_api_token
    token = Token.create!(:user_id => 1, :action => 'api')
    token.update_column(:expires_on, 1.hour.ago)
    assert_nil Token.find_active_user('api', token.plain_value)
  end

  def test_destroy_expired_should_destroy_tokens_with_past_expires_on
    Token.delete_all
    t1 = Token.create!(:user_id => 1, :action => 'api')
    t1.update_column(:expires_on, 1.day.ago)

    t2 = Token.create!(:user_id => 2, :action => 'api',
                       :expires_on => 30.days.from_now)

    assert_difference 'Token.count', -1 do
      Token.destroy_expired
    end
    assert_not Token.exists?(t1.id)
    assert Token.exists?(t2.id)
  end

  def test_destroy_expired_should_destroy_expired_pat
    Token.delete_all
    pat = Token.create!(:user_id => 1, :action => 'pat', :name => 'expired pat')
    pat.update_column(:expires_on, 1.day.ago)

    valid_pat = Token.create!(:user_id => 2, :action => 'pat', :name => 'valid pat',
                              :expires_on => 30.days.from_now)

    assert_difference 'Token.count', -1 do
      Token.destroy_expired
    end
    assert_not Token.exists?(pat.id)
    assert Token.exists?(valid_pat.id)
  end

  def test_destroy_expired_should_not_destroy_api_tokens_without_expires_on
    Token.delete_all
    token = Token.create!(:user_id => 1, :action => 'api',
                          :created_on => 1.year.ago)
    assert_no_difference 'Token.count' do
      Token.destroy_expired
    end
  end

  def test_api_token_should_enforce_max_lifetime_on_creation
    with_settings(:api_token_max_lifetime => '90') do
      user = User.find(2)
      user.api_token&.destroy
      user.reload
      user.api_key
      user.reload
      assert_not_nil user.api_token.expires_on
      assert_in_delta 90.days.from_now, user.api_token.expires_on, 60
    end
  end

  def test_api_token_should_not_set_expires_on_when_max_lifetime_is_zero
    with_settings(:api_token_max_lifetime => '0') do
      user = User.find(2)
      user.api_token&.destroy
      user.reload
      user.api_key
      user.reload
      assert_nil user.api_token.expires_on
    end
  end

  def test_api_token_should_reject_past_expires_on
    token = Token.new(:user_id => 1, :action => 'api',
                      :expires_on => 1.day.ago)
    assert_not token.valid?
    assert_includes token.errors[:expires_on], token.errors.generate_message(:expires_on, :greater_than, count: I18n.l(Time.now, format: :short))
  end

  def test_api_token_should_auto_cap_expires_on_beyond_max_lifetime
    with_settings(:api_token_max_lifetime => '30') do
      token = Token.new(:user_id => 1, :action => 'api',
                        :expires_on => 60.days.from_now)
      token.valid?
      assert token.errors[:expires_on].empty?, "enforce_max_lifetime should auto-cap, not reject"
      assert_in_delta 30.days.from_now.to_i, token.expires_on.to_i, 5
    end
  end

  def test_api_token_should_accept_expires_on_within_max_lifetime
    with_settings(:api_token_max_lifetime => '90') do
      token = Token.new(:user_id => 1, :action => 'api',
                        :expires_on => 30.days.from_now)
      token.valid?
      assert token.errors[:expires_on].empty?
    end
  end
end
