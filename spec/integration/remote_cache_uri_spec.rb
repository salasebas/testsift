# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'tmpdir'
require 'testsift/remote_cache'

RSpec.describe TestSift::RemoteCache, :integration do
  def download_with_env_only
    rakefile = File.expand_path('../../lib/testsift/remote_cache/Rakefile', __dir__)
    FileUtils.mkdir_p('tmp')
    Dir.mktmpdir('testsift-', File.expand_path('tmp')) do |dir|
      File.write(File.join(dir, '.testsift'), '')
      env = {
        'HOME' => dir,
        'GIT_DEFAULT_BRANCH' => 'main',
        'GIT_BRANCH' => 'main',
        'TESTSIFT_LOG_LEVEL' => 'warn',
        'TESTSIFT_REMOTE_CACHE_URI' => "file://#{dir}/remote"
      }
      Open3.capture2e(env, RbConfig.ruby, Gem.bin_path('rake', 'rake'), '-f', rakefile,
                      'testsift:remote_cache:download', chdir: dir)
    end
  end

  it 'warns on download when only TESTSIFT_REMOTE_CACHE_URI is set', :aggregate_failures do
    output, status = download_with_env_only
    expect(status).to be_success
    expect(output).to include('Set TESTSIFT_REMOTE_CACHE_URI and call remote_cache_uri in .testsift')
  end
end
