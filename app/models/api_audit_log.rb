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

class ApiAuditLog < ApplicationRecord
  belongs_to :user, optional: true
  belongs_to :token, optional: true

  validates :path, presence: true
  validates :http_method, presence: true

  scope :recent, -> { order(created_at: :desc) }

  def self.delete_older_than(days)
    total = 0
    cutoff = days.days.ago
    loop do
      batch_ids = where("created_at < ?", cutoff).limit(10_000).pluck(:id)
      break if batch_ids.empty?

      deleted = where(id: batch_ids).delete_all
      total += deleted
      break if batch_ids.size < 10_000

      sleep(0.1)
    end
    total
  end
end
