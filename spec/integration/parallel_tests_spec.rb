# frozen_string_literal: true

# End-to-end integration for parallel_tests + the v2 hook chain.
# Drives the benchmark ruby_app fixture via `parallel_rspec spec` in a
# subprocess, then asserts that:
#
#   - every worker exits green
#   - per-worker cache dirs are purged at exit
#   - the top-level cache has every FILENAMES entry present and sees
#     all example ids the workers observed (union-of-peers merge)
#   - the lock file is cleaned up after the last worker finishes
#   - a warm run produces a zero-re-run filter decision
#     (filter-decision assertion, not just exit status)
#
# Depends on the `parallel_tests` gem being in the fixture's Gemfile.

require 'bundler'
require 'fileutils'
require 'json'
require 'open3'
require 'set'
require 'tmpdir'

# Module-scoped fixture constants + helpers (mirrors
# RailsAppSpecHelpers from rails_app_spec.rb). Keeps `let` out of the before(:all) hook that installs the
# fixture's bundle - RSpec disallows memoized accessors there.
module ParallelTestsSpecHelpers
  FIXTURE_ROOT = File.expand_path('../../benchmark/fixtures/ruby_app', __dir__)
  CACHE_ROOT = File.join(FIXTURE_ROOT, 'testsift_cache')
  REPORT_ROOT = File.join(FIXTURE_ROOT, 'testsift_report')
  COVERAGE_ROOT = File.join(FIXTURE_ROOT, 'testsift_coverage')
  LOCK_FILE = File.join(FIXTURE_ROOT, 'testsift.lock')
  SCRUB_PATHS = [CACHE_ROOT, REPORT_ROOT, COVERAGE_ROOT, LOCK_FILE].freeze

  module_function

  def ensure_bundle!
    Bundler.with_unbundled_env do
      Dir.chdir(FIXTURE_ROOT) do
        unless system('bundle', 'check', out: File::NULL, err: File::NULL)
          out, status = Open3.capture2e('bundle', 'install', '--quiet')
          raise "bundle install failed in #{FIXTURE_ROOT}:\n#{out}" unless status.success?
        end
      end
    end
  end

  def run_parallel(files = ['spec'], env: {})
    Bundler.with_unbundled_env do
      Open3.capture2e(env, 'bundle', 'exec', 'parallel_rspec', '-n', '2', *files,
                      chdir: FIXTURE_ROOT)
    end
  end

  def run_worker(number)
    env = { 'TEST_ENV_NUMBER' => number, 'PARALLEL_TEST_GROUPS' => nil }
    out, status = Bundler.with_unbundled_env do
      Open3.capture2e(env, 'bundle', 'exec', 'rspec', 'spec/discount_spec.rb', chdir: FIXTURE_ROOT)
    end
    expect(status).to be_success, out
    out
  end

  def scrub!
    FileUtils.rm_rf(SCRUB_PATHS)
  end

  def load_last_run
    JSON.parse(File.read(File.join(CACHE_ROOT, 'last_run.json'), encoding: 'UTF-8'))
  end

  def load_top_cache_file(name)
    run_id = load_last_run.fetch('run_id')
    JSON.parse(File.read(File.join(CACHE_ROOT, run_id, name), encoding: 'UTF-8'))
  end
end

# rubocop:disable RSpec/DescribeClass, RSpec/MultipleExpectations, RSpec/BeforeAfterAll
RSpec.describe 'parallel_tests v2 engine integration' do
  include ParallelTestsSpecHelpers

  before(:all) { ParallelTestsSpecHelpers.ensure_bundle! }

  around do |example|
    ParallelTestsSpecHelpers.scrub!
    example.run
    ParallelTestsSpecHelpers.scrub!
  end

  describe 'workers without PARALLEL_TEST_GROUPS' do
    it 'warns and runs the first worker without publishing a partial cache' do
      out = run_worker('')
      expect(File).not_to exist(ParallelTestsSpecHelpers::CACHE_ROOT)
      expect(out).to include('TEST_ENV_NUMBER', 'PARALLEL_TEST_GROUPS', '6 examples, 0 failures')
    end

    it 'runs a numbered worker without filtering or replacing the previous snapshot' do
      run_parallel
      previous = load_top_cache_file('all_examples.json')
      out = run_worker('2')
      expect(load_top_cache_file('all_examples.json')).to eq(previous)
      expect(out).to include('6 examples, 0 failures')
    end
  end

  describe 'cold parallel run' do
    it 'exits green with every worker completing' do
      out, status = run_parallel

      expect(status.exitstatus).to eq(0), "parallel run failed:\n#{out}"
      expect(out).to include('2 processes for')
    end

    it 'purges per-worker parallel_tests_N directories on the last worker' do
      run_parallel

      stragglers = Dir.glob(File.join(ParallelTestsSpecHelpers::CACHE_ROOT, 'parallel_tests_*'))
      expect(stragglers).to be_empty, "leftover worker dirs: #{stragglers.inspect}"
    end

    it 'writes a merged top-level snapshot with every FILENAMES entry present' do
      run_parallel

      run_id = load_last_run.fetch('run_id')
      TestSift::Storage::JsonBackend::FILENAMES.each do |filename|
        expect(File).to exist(File.join(ParallelTestsSpecHelpers::CACHE_ROOT, run_id, filename)), "missing #{filename}"
      end
    end

    it 'removes the lock file once the last worker completes' do
      run_parallel

      expect(File.exist?(ParallelTestsSpecHelpers::LOCK_FILE)).to be(false)
    end

    it 'unions example ids from both workers into the top-level snapshot' do
      run_parallel

      all_examples = load_top_cache_file('all_examples.json')
      # The fixture has 3 spec files; parallel_rspec distributes them
      # across 2 workers and the merge union gathers every example.
      expect(all_examples.keys).not_to be_empty
      expect(all_examples.keys.size).to be >= 3
    end

    # Pre-fix, every worker emitted reports into per-worker
    # `parallel_tests_N` dirs and then `purge_worker_dirs!` deleted
    # them, leaving zero usable output for the user. Now the
    # last-process merge emits reporters ONCE at the top-level
    # location BEFORE the purge, so the user sees one HTML report,
    # one JSON report, and zero leftover per-worker report dirs.
    # rubocop:disable RSpec/ExampleLength
    it 'writes a single merged HTML + JSON report at the top-level report dir' do
      run_parallel

      report_root = ParallelTestsSpecHelpers::REPORT_ROOT
      expect(File).to(exist(File.join(report_root, 'index.html')),
                      'expected merged HTML report at testsift_report/index.html')
      expect(File).to(exist(File.join(report_root, 'report.json')),
                      'expected merged JSON report at testsift_report/report.json')

      stragglers = Dir.glob(File.join(report_root, 'parallel_tests_*'))
      expect(stragglers).to(be_empty, "leftover per-worker report dirs: #{stragglers.inspect}")
    end
    # rubocop:enable RSpec/ExampleLength
  end

  def write_host_specs(dir)
    File.write(File.join(dir, 'helper.rb'), <<~'RUBY')
      def shared_case(host)
        it('works') { puts "ran host #{host}" }
      end
    RUBY
    %w[a b].map do |host|
      file = File.join(dir, "#{host}_spec.rb")
      File.write(file, <<~RUBY)
        require_relative 'helper'
        RSpec.describe 'shared group' do
          shared_case('#{host}')
          it('unique #{host}') { puts 'ran unique' }
        end
      RUBY
      file
    end
  end

  def run_with_required_spec(*options)
    Dir.mktmpdir('hosts', ParallelTestsSpecHelpers::FIXTURE_ROOT) do |dir|
      direct = File.join(dir, 'direct_spec.rb')
      indirect = File.join(dir, 'indirect_spec.rb')
      File.write(direct, <<~RUBY)
        RSpec.describe 'loaded by both workers' do
          it('works') { raise 'direct invocation failed' unless defined?(INDIRECT) }
        end
      RUBY
      File.write(indirect, <<~RUBY)
        sleep 0.4 if ENV['PARALLEL_TEST_GROUPS'] == '1'
        INDIRECT = true
        require_relative 'direct_spec'
      RUBY
      expect(run_parallel([indirect]).last.exitstatus).to eq(0)
      expect(load_top_cache_file('all_examples.json').size).to eq(1)
      run_parallel([*options, direct, indirect])
    end
  end

  def check_hosts(files, warnings: true)
    out, status = run_parallel(files, env: { 'TESTSIFT_FAIL_ON_DUPLICATES' => warnings.to_s })
    expect(status.exitstatus).to eq(0), out
    expect(out).to include('ran host a', 'ran host b')
    expect(out.scan('2 duplicate example(s)').size).to eq(warnings ? 1 : 0)
    expect(load_top_cache_file('duplicate_examples.json').values.map(&:size)).to eq([2])
    out
  end

  describe 'warm parallel run' do
    it 'runs a shared helper on both workers but skips their distinct cached examples' do
      Dir.mktmpdir('hosts', ParallelTestsSpecHelpers::FIXTURE_ROOT) do |dir|
        files = write_host_specs(dir)
        expect(check_hosts(files)).to include('ran unique')
        expect(check_hosts(files, warnings: false)).not_to include('ran unique')
      end
    end

    it 'runs both hosts when only one was cached before the parallel run' do
      Dir.mktmpdir('hosts', ParallelTestsSpecHelpers::FIXTURE_ROOT) do |dir|
        files = write_host_specs(dir)
        expect(run_parallel([files.first]).first).to include('ran host a')
        check_hosts(files)
      end
    end

    it 'does not reuse a helper result from a host absent from the current workers' do
      Dir.mktmpdir('hosts', ParallelTestsSpecHelpers::FIXTURE_ROOT) do |dir|
        a, b = write_host_specs(dir)
        expect(run_parallel([a]).first).to include('ran host a')
        expect(run_parallel([b, 'spec/discount_spec.rb']).first).to include('ran host b')
      end
    end

    it 'exposes a failure in a directly selected spec that a peer also requires' do
      out, status = run_with_required_spec
      expect(status.exitstatus).to eq(1), out
      expect(out).to include('direct invocation failed', '2 examples, 1 failure')
      expect(load_top_cache_file('duplicate_examples.json').values.map(&:size)).to eq([2])
    end

    it 'runs the direct spec before a delayed --only-group peer announces its identities' do
      out, status = run_with_required_spec('--only-group', '1,2')
      expect(status.exitstatus).to eq(1), out
      expect(out).to include('direct invocation failed', '2 examples, 1 failure')
      expect(out.scan('2 duplicate example(s)').size).to eq(1)
    end

    it 'preserves unselected examples after a narrower parallel run' do
      run_parallel
      ids = load_top_cache_file('all_examples.json').keys
      run_parallel(%w[spec/calculator_spec.rb spec/discount_spec.rb])
      run_parallel
      expect(load_top_cache_file('skipped_examples.json')).to match_array(ids)
    end

    it 'skips every example on the second invocation (cache round-trip via the merged snapshot)' do
      run_parallel
      cold_examples = load_top_cache_file('all_examples.json').keys

      run_parallel
      warm_skipped = load_top_cache_file('skipped_examples.json')

      expect(warm_skipped).to match_array(cold_examples)
    end
  end
end
# rubocop:enable RSpec/DescribeClass, RSpec/MultipleExpectations, RSpec/BeforeAfterAll
