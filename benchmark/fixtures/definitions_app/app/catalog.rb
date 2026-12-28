# frozen_string_literal: true

module Catalog
  def self.accepts?(**attributes)
    Book.new(state: 'live', name: 'Dune', **attributes).valid?
  end

  def self.revalidate
    Book.where(name: 'Emma').all?(&:valid?)
  end

  def self.names
    Book.sorted.pluck(:name)
  end
end
