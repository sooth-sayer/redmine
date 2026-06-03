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

class Token < ApplicationRecord
  belongs_to :user
  validates_uniqueness_of :value, :scope => :action, :case_sensitive => true

  before_validation :enforce_max_lifetime, :on => :create
  validate :validate_expires_on, :if => lambda { action == 'api' || action == 'pat' }
  validate :validate_scopes, :if => lambda { scopes.present? }
  validates :name, :presence => true, :length => {:maximum => 255}, :if => lambda { action == 'pat' }

  before_create :delete_previous_tokens, :generate_new_token
  after_create :instrument_token_created

  attr_accessor :plain_value

  cattr_accessor :validity_time
  self.validity_time = 1.day

  class << self
    attr_reader :actions

    def add_action(name, options)
      options.assert_valid_keys(:max_instances, :validity_time)
      @actions ||= {}
      @actions[name.to_s] = options
    end
  end

  add_action :api,       max_instances: 1,  validity_time: nil
  add_action :autologin, max_instances: 10, validity_time: Proc.new {Setting.autologin.to_i.days}
  add_action :feeds,     max_instances: 1,  validity_time: nil
  add_action :recovery,  max_instances: 1,  validity_time: Proc.new {Token.validity_time}
  add_action :register,  max_instances: 1,  validity_time: Proc.new {Token.validity_time}
  add_action :session,   max_instances: 10, validity_time: nil
  add_action :twofa_backup_code, max_instances: 10, validity_time: nil
  add_action :pat,              max_instances: 10, validity_time: nil

  HASHED_ACTIONS = %w[api pat].freeze

  def generate_new_token
    plain = Token.generate_token_value
    if HASHED_ACTIONS.include?(action)
      self.plain_value = plain
      self.value = Token.hash_value(plain)
    else
      self.value = plain
    end
  end

  def self.hash_value(plain)
    pepper = Redmine::Configuration['token_hash_pepper'].presence
    if pepper
      OpenSSL::HMAC.hexdigest('SHA256', pepper, plain)
    else
      Digest::SHA256.hexdigest(plain)
    end
  end

  # Return true if token has expired
  def expired?
    return true if expires_on.present? && Time.current >= expires_on

    validity_time = self.class.invalid_when_created_before(action)
    validity_time.present? && created_on < validity_time
  end

  def max_instances
    Token.actions.has_key?(action) ? Token.actions[action][:max_instances] : 1
  end

  def scope_list
    return [] if scopes.blank?

    scopes.split(',').map(&:strip).map(&:to_sym)
  end

  def scope_list=(list)
    self.scopes = list.present? ? Array(list).map(&:to_s).join(',') : nil
  end

  def scoped?
    scopes.present?
  end

  def self.invalid_when_created_before(action = nil)
    if Token.actions.has_key?(action)
      validity_time = Token.actions[action][:validity_time]
      validity_time = validity_time.call if validity_time.respond_to? :call
    else
      validity_time = self.validity_time
    end

    if validity_time
      Time.current - validity_time
    end
  end

  # Delete all expired tokens
  def self.destroy_expired
    t = Token.arel_table

    # Unknown actions have default validity_time
    condition = t[:action].not_in(self.actions.keys).and(t[:created_on].lt(invalid_when_created_before))

    self.actions.each_key do |action|
      validity_time = invalid_when_created_before(action)

      # Do not delete tokens, which don't become invalid
      next if validity_time.nil?

      condition = condition.or(
        t[:action].eq(action).and(t[:created_on].lt(validity_time))
      )
    end

    # Also destroy tokens with explicit expires_on that have passed
    condition = condition.or(
      t[:expires_on].not_eq(nil).and(t[:expires_on].lt(Time.current))
    )

    # delete_all bypasses callbacks for performance on bulk cleanup
    Token.where(condition).delete_all
  end

  # Returns the active user who owns the key for the given action
  def self.find_active_user(action, key, validity_days=nil)
    user = find_user(action, key, validity_days)
    if user && user.active?
      user
    end
  end

  # Returns the user who owns the key for the given action
  def self.find_user(action, key, validity_days=nil)
    token = find_token(action, key, validity_days)
    if token
      token.user
    end
  end

  # Returns the token for action and key with an optional
  # validity duration (in number of days)
  def self.find_token(action, key, validity_days=nil)
    action = action.to_s
    key = key.to_s
    return nil unless action.present? && /\A[a-z0-9]+\z/i.match?(key)

    lookup_value = HASHED_ACTIONS.include?(action) ? hash_value(key) : key
    token = Token.find_by(:action => action, :value => lookup_value)
    return unless token
    return unless token.action == action

    validate_found_token(token, lookup_value, validity_days)
  end

  def self.find_token_for_actions(actions, key, validity_days=nil)
    key = key.to_s
    return nil unless key.present? && /\A[a-z0-9]+\z/i.match?(key)

    actions = actions.map(&:to_s)
    unless (actions - HASHED_ACTIONS).empty?
      raise ArgumentError, "find_token_for_actions only supports hashed actions: #{HASHED_ACTIONS.join(', ')}"
    end

    lookup_value = hash_value(key)
    token = Token.where(action: actions, value: lookup_value).first

    validate_found_token(token, lookup_value, validity_days)
  end

  def self.validate_found_token(token, lookup_value, validity_days)
    return unless token
    return unless ActiveSupport::SecurityUtils.secure_compare(token.value.to_s, lookup_value)
    return unless token.user
    return unless validity_days.nil? || (token.created_on > validity_days.days.ago)
    return if token.expired?

    token
  end
  private_class_method :validate_found_token

  def self.generate_token_value
    Redmine::Utils.random_hex(20)
  end

  private

  def instrument_token_created
    return unless HASHED_ACTIONS.include?(action)

    ActiveSupport::Notifications.instrument('token.created.redmine', action: action, user_id: user_id, scoped: scoped?)
  end

  def validate_expires_on
    if expires_on.present? && expires_on <= Time.current
      errors.add(:expires_on, :greater_than, count: I18n.l(Time.current, format: :short))
    end
  end

  def validate_scopes
    invalid = scope_list - self.class.available_scopes
    if invalid.any?
      errors.add(:scopes, :invalid)
    end
  end

  def self.available_scopes
    Redmine::AccessControl.permissions.map(&:name)
  end

  # Runs before validation so validate_expires_on sees the final value.
  # Consistent behavior: always auto-cap to max_lifetime, never error.
  def enforce_max_lifetime
    return unless HASHED_ACTIONS.include?(action)

    max_lifetime = Setting.api_token_max_lifetime.to_i
    return unless max_lifetime > 0

    max_date = Time.current + max_lifetime.days
    if expires_on.blank?
      self.expires_on = max_date
    elsif expires_on > max_date
      self.expires_on = max_date
    end
  end

  # Removes obsolete tokens (same user and action)
  def delete_previous_tokens
    if user
      scope = Token.where(:user_id => user.id, :action => action)
      if max_instances > 1
        ids = scope.order(:updated_on => :desc).offset(max_instances - 1).ids
        if ids.any?
          Token.delete(ids)
        end
      else
        scope.delete_all
      end
    end
  end
end
