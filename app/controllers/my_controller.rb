# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

class MyController < ApplicationController
  self.main_menu = false
  before_action :require_login
  # let user change user's password when user has to
  skip_before_action :check_password_change, :check_twofa_activation, :only => :password

  accept_api_auth :account

  require_sudo_mode :account, only: :put
  require_sudo_mode :reset_atom_key, :reset_api_key, :show_api_key, :destroy,
                    :create_personal_access_token, :destroy_personal_access_token

  before_action :check_token_creation_rate, :only => [:reset_api_key, :create_personal_access_token]

  TOKEN_CREATION_LIMIT = 5
  TOKEN_CREATION_WINDOW = 1.hour

  helper :issues
  helper :users
  helper :custom_fields
  helper :queries
  helper :activities

  def index
    page
    render :action => 'page'
  end

  # Show user's page
  def page
    @user = User.current
    @groups = @user.pref.my_page_groups
    @blocks = @user.pref.my_page_layout
  end

  # Edit user's account
  def account
    @user = User.current
    @pref = @user.pref
    @personal_access_tokens = @user.personal_access_tokens.order(created_on: :desc)
    if request.put?
      @user.safe_attributes = params[:user]
      @user.pref.safe_attributes = params[:pref]
      if @user.save
        @user.pref.save
        respond_to do |format|
          format.html do
            flash[:notice] = l(:notice_account_updated)
            redirect_to my_account_path
          end
          format.api  {render_api_ok}
        end
        return
      else
        respond_to do |format|
          format.html {render :action => :account}
          format.api  {render_validation_errors(@user)}
        end
      end
    end
  end

  # Destroys user's account
  def destroy
    @user = User.current
    unless @user.own_account_deletable?
      redirect_to my_account_path
      return
    end

    if request.post? && params[:confirm]
      @user.destroy
      if @user.destroyed?
        logout_user
        flash[:notice] = l(:notice_account_deleted)
      end
      redirect_to home_path
    end
  end

  # Manage user's password
  def password
    @user = User.current
    unless @user.change_password_allowed?
      flash[:error] = l(:notice_can_t_change_password)
      redirect_to my_account_path
      return
    end
    if request.post?
      if !@user.check_password?(params[:password])
        flash.now[:error] = l(:notice_account_wrong_password)
      elsif params[:password] == params[:new_password]
        flash.now[:error] = l(:notice_new_password_must_be_different)
      else
        @user.password, @user.password_confirmation = params[:new_password], params[:new_password_confirmation]
        @user.must_change_passwd = false
        if @user.save
          # The session token was destroyed by the password change, generate a new one
          session[:tk] = @user.generate_session_token
          Mailer.deliver_password_updated(@user, User.current)
          flash[:notice] = l(:notice_account_password_updated)
          redirect_to my_account_path
        end
      end
    end
    no_store
  end

  # Create a new feeds key
  def reset_atom_key
    if request.post?
      if User.current.atom_token
        User.current.atom_token.destroy
        User.current.reload
      end
      User.current.atom_key
      flash[:notice] = l(:notice_feeds_access_key_reseted)
    end
    redirect_to my_account_path
  end

  def show_api_key
    @user = User.current
    no_store
  end

  # Create a new API key with expiration per admin policy.
  # Plaintext shown via flash.now + render (never stored in session cookie).
  def reset_api_key
    if request.post?
      if User.current.api_token
        User.current.api_token.destroy
        User.current.reload
      end
      plain_key = User.current.api_key
      flash.now[:warning] = l(:notice_api_key_shown_once, :value => plain_key)
      if User.current.api_token&.expires_on
        flash.now[:notice] = l(:notice_api_access_key_reseted_with_expiration,
                               :value => format_time(User.current.api_token.expires_on))
      else
        flash.now[:notice] = l(:notice_api_access_key_reseted)
      end
    end
    no_store
    prepare_account_variables
    render :action => 'account'
  end

  def create_personal_access_token
    if request.post?
      @user = User.current
      pat_limit = Token.actions.dig('pat', :max_instances) || 10
      if @user.personal_access_tokens.count >= pat_limit
        flash[:error] = l(:error_pat_limit_reached)
        redirect_to my_account_path
        return
      end

      attrs = {action: 'pat', name: params[:pat_name]}
      if params[:pat_scopes].present?
        user_permissions = @user.roles.flat_map(&:permissions).uniq.map(&:to_s)
        allowed = Array(params[:pat_scopes]).select { |s| user_permissions.include?(s) }
        attrs[:scopes] = allowed.join(',') if allowed.present?
      end

      max_lifetime = Setting.api_token_max_lifetime.to_i
      if params[:pat_expires_on].present?
        parsed = begin
          DateTime.parse(params[:pat_expires_on])
        rescue ArgumentError, TypeError
          nil
        end
        attrs[:expires_on] = parsed if parsed && parsed > Time.current && parsed.year <= 9999
      elsif max_lifetime > 0
        attrs[:expires_on] = Time.current + max_lifetime.days
      end

      token = @user.personal_access_tokens.build(attrs)
      if token.save
        flash.now[:warning] = l(:notice_pat_created_once, value: token.plain_value)
        if token.expires_on
          flash.now[:notice] = l(:notice_pat_created_with_expiration,
                                 name: token.name,
                                 value: format_time(token.expires_on))
        else
          flash.now[:notice] = l(:notice_pat_created, name: token.name)
        end
      else
        flash.now[:error] = token.errors.full_messages.join(', ')
      end
    end
    no_store
    prepare_account_variables
    render :action => 'account'
  end

  def destroy_personal_access_token
    if request.delete? || request.post?
      @user = User.current
      token = @user.personal_access_tokens.find_by(id: params[:id])
      if token
        token.destroy
        flash[:notice] = l(:notice_pat_revoked, name: token.name)
      end
    end
    redirect_to my_account_path
  end

  def update_page
    @user = User.current
    block_settings = params[:settings] || {}

    block_settings.each do |block, settings|
      @user.pref.update_block_settings(block, settings.to_unsafe_hash)
    end
    @user.pref.save
    @updated_blocks = block_settings.keys
  end

  # Add a block to user's page
  # The block is added on top of the page
  # params[:block] : id of the block to add
  def add_block
    @user = User.current
    @block = params[:block]
    if @user.pref.add_block @block
      @user.pref.save
      respond_to do |format|
        format.html {redirect_to my_page_path}
        format.js
      end
    else
      render_error :status => 422
    end
  end

  # Remove a block to user's page
  # params[:block] : id of the block to remove
  def remove_block
    @user = User.current
    @block = params[:block]
    @user.pref.remove_block @block
    @user.pref.save
    respond_to do |format|
      format.html {redirect_to my_page_path}
      format.js
    end
  end

  # Change blocks order on user's page
  # params[:group] : group to order (top, left or right)
  # params[:blocks] : array of block ids of the group
  def order_blocks
    @user = User.current
    @user.pref.order_blocks params[:group], params[:blocks]
    @user.pref.save
    head :ok
  end

  private

  def prepare_account_variables
    @user = User.current
    @pref = @user.pref
    @personal_access_tokens = @user.personal_access_tokens.order(created_on: :desc)
  end

  # Uses Rails.cache to count creation attempts (not existing token rows),
  # so the limit cannot be bypassed by delete_previous_tokens removing old tokens.
  def check_token_creation_rate
    cache_key = "token_creation_rate:#{User.current.id}"
    count = Rails.cache.increment(cache_key, 1, expires_in: TOKEN_CREATION_WINDOW)
    if count.nil?
      Rails.cache.write(cache_key, 1, expires_in: TOKEN_CREATION_WINDOW)
    elsif count > TOKEN_CREATION_LIMIT
      flash[:error] = l(:error_too_many_token_creations)
      redirect_to my_account_path
    end
  end
end
