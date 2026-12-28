# frozen_string_literal: true

class Book < ApplicationRecord
  include Publishable

  belongs_to :author, optional: true
  validates :name, length: { maximum: 10 }
  scope :sorted, -> { order(:name) }
end
