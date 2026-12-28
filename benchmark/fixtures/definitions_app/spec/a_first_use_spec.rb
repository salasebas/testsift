# frozen_string_literal: true

require 'spec_helper'

# Runs first. Under lazy loading, every app file loads here and later examples
# execute no line of the class bodies they depend on.
RSpec.describe 'first use' do
  it 'loads the application' do
    expect([Limits, Author, Book, Catalog]).to all(be_a(Module))
  end
end
