# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../../benchmark/oss/boot'
require_relative '../../benchmark/oss/run'

RSpec.describe OSSBenchmark::Boot, if: RUBY_ENGINE == 'ruby' && RUBY_PLATFORM.match?(/linux|darwin/) do
  let(:root) { Dir.mktmpdir('testsift-oss-boot') }
  let(:results) { File.join(root, 'results') }
  let(:boot) { File.expand_path('../../benchmark/oss/boot.rb', __dir__) }

  before do
    FileUtils.mkdir_p(results)
    File.write(File.join(root, 'sample_spec.rb'), <<~RUBY)
      RSpec.describe 'sample' do
        it('passes') { expect(1).to eq(1) }
        it('fails') { expect(1).to eq(2) }
        it('forks') { Process.wait(fork { nil }) }
        it('is filtered', :skip_me) { raise 'never runs' }
      end
    RUBY
  end

  after { FileUtils.rm_rf(root) }

  def telemetry(tracer, worker: nil)
    env = { 'RUBYOPT' => "-r#{boot}", 'OSS_RESULTS' => results, 'OSS_TRACER' => tracer,
            'TEST_ENV_NUMBER' => worker, 'PARALLEL_TEST_GROUPS' => nil,
            'BUNDLE_GEMFILE' => File.expand_path('../../Gemfile', __dir__), 'TESTSIFT_DISABLE' => nil }
    Open3.capture2e(env, 'bundle', 'exec', 'rspec', '--tag', '~skip_me', 'sample_spec.rb', chdir: root)
    files = Dir[File.join(results, 'process.*.json')]
    raise "expected one telemetry file, got #{files.size}" unless files.one?

    JSON.parse(File.read(files.first))
  end

  it 'records only the examples RSpec executed, with their statuses and exit status' do
    expect(telemetry(nil)).to include('finished' => true, 'exit_status' => 1, 'tracer' => nil,
                                      'examples' => contain_exactly([anything, 'passed'], [anything, 'passed'],
                                                                    [anything, 'failed']))
  end

  def measurements(previous_manifest: nil)
    runner = instance_double(OSSBenchmark::Runner, options: {})
    workspace = instance_double(OSSBenchmark::Workspace, spec: {}, path: root)
    OSSBenchmark::ProjectRun.new(runner, workspace, root).measurements(root, 'testsift',
                                                                       previous_manifest: previous_manifest)
  end

  it 'matches the worker identities to the cache written by the tracer' do
    telemetry('testsift')
    expect(measurements).to include(executed: 3, cache_examples: 3, missing_cache_examples: 0, cache_error: nil,
                                    processes: [include('failures' => 1)])
  end

  it 'counts executed duplicates separately from cacheable examples' do
    File.write(File.join(root, 'sample_spec.rb'), "RSpec.describe('dup') { 2.times { it('passes') {} } }", mode: 'a')

    telemetry('testsift')
    expect(measurements).to include(executed: 5, cache_examples: 3, duplicate_examples: 2,
                                    duplicate_ids: contain_exactly('./sample_spec.rb[2:1]', './sample_spec.rb[2:2]'),
                                    missing_cache_examples: 0, cache_error: nil)
  end

  it 'rejects an intact example list with an empty dependency graph' do
    telemetry('testsift')
    File.write(Dir[File.join(root, 'testsift_cache', '*', 'dependency.json')].fetch(0), '{}')
    expect(measurements).to include(cache_examples: 3, cache_error: /dependency.json/)
  end

  it 'rejects dependencies without file metadata' do
    telemetry('testsift')
    File.write(Dir[File.join(root, 'testsift_cache', '*', 'all_files.json')].fetch(0), '{}')
    expect(measurements).to include(cache_examples: 3, cache_error: /all_files.json/)
  end

  it 'rejects an unchanged seed even when it holds all expected examples' do
    telemetry('testsift')
    restored = File.stat(File.join(root, 'testsift_cache', 'last_run.json'))
    expect(measurements(previous_manifest: restored)).to include(cache_error: /did not replace/)
  end

  it 'includes both change analysis and RSpec filtering in selection time' do
    worker = telemetry('testsift')
    phases = worker.fetch('filter_seconds') + worker.fetch('rspec_filter_seconds')
    expect(worker.fetch('selection_seconds')).to eq(phases)
  end

  it 'starts the requested tracer before the suite loads' do
    expect(telemetry('testsift')).to include('tracer_started' => true, 'tracer_version' => TestSift::VERSION,
                                             'selection_seconds' => be_positive,
                                             'identities' => have_attributes(size: 3),
                                             'examples' => have_attributes(size: 3))
  end

  it 'records executed examples when TestSift declines to trace a worker', :aggregate_failures do
    worker = telemetry('testsift', worker: '2')
    expect(worker).to include('tracer_started' => false, 'finished' => true, 'examples' => have_attributes(size: 3))
    expect(worker).not_to have_key('selection_seconds')
  end
end
