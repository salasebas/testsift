# frozen_string_literal: true

require 'active_record'
require 'zeitwerk'

loader = Zeitwerk::Loader.new
loader.push_dir(File.expand_path('../app', __dir__))
loader.setup
loader.eager_load if ENV['EAGER_LOAD'] == '1'

ActiveRecord::Base.establish_connection(adapter: 'sqlite3', database: ':memory:')
ActiveRecord::Schema.verbose = false
ActiveRecord::Schema.define do
  create_table(:authors) { |table| table.string :name }
  create_table(:books) do |table|
    table.string :name
    table.string :state
    table.integer :author_id
  end
  execute("INSERT INTO books (name, state) VALUES ('Emma', 'live'), ('Dune', 'live')")
end

RSpec.configure { |config| config.order = :defined }
