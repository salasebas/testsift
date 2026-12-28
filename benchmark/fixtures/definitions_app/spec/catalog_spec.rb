# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'the catalog' do
  it 'rejects a long name' do
    expect(Catalog.accepts?(name: 'a' * 11)).to be(false)
  end

  it 'rejects a blank name' do
    expect(Catalog.accepts?(name: '')).to be(false)
  end

  it 'rejects an unknown state' do
    expect(Catalog.accepts?(state: 'lost')).to be(false)
  end

  it 'keeps stored books valid' do
    expect(Catalog.revalidate).to be(true)
  end

  it 'sorts names' do
    expect(Catalog.names).to eq(%w[Dune Emma])
  end

  it 'allows three loans' do
    expect(Limits::LOANS).to eq(3)
  end

  it 'uses no application code' do
    expect(1 + 1).to eq(2)
  end
end
