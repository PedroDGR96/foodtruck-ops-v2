class Business < ApplicationRecord
  include SoftDelete

  has_many :users, dependent: :restrict_with_exception
  has_many :integration_settings, dependent: :restrict_with_exception

  validates :name, :currency, :timezone, presence: true
end
