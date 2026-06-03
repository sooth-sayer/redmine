# frozen_string_literal: true

require_relative '../test_helper'

class TokenScopesTest < ActiveSupport::TestCase
  def setup
    User.current = nil
  end

  def test_scope_list_should_return_empty_array_when_scopes_blank
    token = Token.new(:action => 'api')
    assert_equal [], token.scope_list
  end

  def test_scope_list_should_parse_comma_separated_scopes
    token = Token.new(:action => 'api', :scopes => 'view_issues,add_issues')
    assert_equal [:view_issues, :add_issues], token.scope_list
  end

  def test_scope_list_assignment_should_serialize_to_comma_separated
    token = Token.new(:action => 'api')
    token.scope_list = [:view_issues, :add_issues, :view_project]
    assert_equal 'view_issues,add_issues,view_project', token.scopes
  end

  def test_scope_list_assignment_with_nil_should_clear_scopes
    token = Token.new(:action => 'api', :scopes => 'view_issues')
    token.scope_list = nil
    assert_nil token.scopes
  end

  def test_scoped_should_return_false_when_no_scopes
    token = Token.new(:action => 'api')
    assert_not token.scoped?
  end

  def test_scoped_should_return_true_when_scopes_present
    token = Token.new(:action => 'api', :scopes => 'view_issues')
    assert token.scoped?
  end

  def test_scoped_token_should_limit_user_permissions
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api',
                          :scopes => 'view_issues')

    found_token = Token.find_token('api', token.plain_value)
    assert_not_nil found_token
    assert found_token.scoped?

    user.oauth_scope = found_token.scope_list
    project = Project.find(1)

    assert user.allowed_to?(:view_issues, project)
    assert_not user.allowed_to?(:add_issues, project)
    assert_not user.allowed_to?(:edit_issues, project)
  end

  def test_scoped_token_with_multiple_scopes
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api',
                          :scopes => 'view_issues,add_issues,log_time')

    user.oauth_scope = token.scope_list
    project = Project.find(1)

    assert user.allowed_to?(:view_issues, project)
    assert user.allowed_to?(:add_issues, project)
    assert user.allowed_to?(:log_time, project)
    assert_not user.allowed_to?(:edit_issues, project)
  end

  def test_unscoped_token_should_not_limit_user_permissions
    user = User.find(2)
    token = Token.create!(:user => user, :action => 'api')

    assert_not token.scoped?

    project = Project.find(1)
    assert user.allowed_to?(:view_issues, project)
    assert user.allowed_to?(:add_issues, project)
  end

  def test_scoped_admin_token_without_admin_scope_should_not_be_admin
    admin = User.find(1)
    assert admin.admin?

    admin.oauth_scope = [:view_issues]
    assert_not admin.admin?
  end

  def test_scoped_admin_token_with_admin_scope_should_be_admin
    admin = User.find(1)
    admin.oauth_scope = [:view_issues, :admin]
    assert admin.admin?
  end

  def test_token_with_invalid_scopes_should_be_invalid
    token = Token.new(:user_id => 1, :action => 'api',
                      :scopes => 'view_issues,totally_fake_scope')
    assert_not token.valid?
    assert token.errors[:scopes].any?
  end

  def test_token_with_valid_scopes_should_be_valid
    token = Token.new(:user_id => 1, :action => 'api',
                      :scopes => 'view_issues')
    token.valid?
    assert token.errors[:scopes].empty?
  end
end
