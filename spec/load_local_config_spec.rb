# frozen_string_literal: true

require 'tmpdir'

RSpec.describe TestSift::Configuration, '#configure' do
  def load_config(body)
    Dir.mktmpdir do |dir|
      stub_const('TestSift::Configuration', described_class.dup)
      allow(TestSift).to receive(:root).and_return(dir)
      File.write(File.join(dir, '.testsift'), body)
      load File.expand_path('../lib/testsift/load_local_config.rb', __dir__)
    end
  end

  it 'suggests a correction for a bare call without arguments' do
    expect { load_config('TestSift.configure { track_rails_defaultz }') }
      .to raise_error(TestSift::Configuration::InvalidUsageError, /did you mean "track_rails_defaults"/)
  end

  it 'preserves a NoMethodError raised without a receiver' do
    expect { load_config("TestSift.configure { raise NoMethodError.new('helper failed', :track_filez) }") }
      .to raise_error(NoMethodError, /helper failed/)
  end
end
