# frozen_string_literal: true

module Publishable
  extend ActiveSupport::Concern

  included do
    validates :state, inclusion: { in: %w[draft live] }
  end
end
