# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Book do
  it 'limits the name' do
    expect(described_class.new(name: 'a' * 11, state: 'live')).not_to be_valid
  end

  it 'requires a name' do
    expect(described_class.new(state: 'live')).not_to be_valid
  end

  it 'restricts the state' do
    expect(described_class.new(name: 'Dune', state: 'lost')).not_to be_valid
  end

  it 'belongs to an author' do
    expect(described_class.new(author: Author.new(name: 'Jane')).author.name).to eq('Jane')
  end
end
