# frozen_string_literal: true

require 'spec_helper'
require 'bundler'
require 'fileutils'
require 'json'
require 'open3'
require 'timeout'
require 'tmpdir'

# rubocop:disable RSpec/DescribeClass, RSpec/MultipleExpectations, RSpec/ExampleLength
RSpec.describe 'Duplicate example identities' do
  let(:gemfile_path) { File.expand_path('../../Gemfile', __dir__) }
  let(:directory) { Dir.mktmpdir }
  let(:warning) { '2 duplicate example(s) across 1 identity hash' }
  let(:selected_group_setup) do
    <<~RUBY
      require 'parallel_tests'
      require 'testsift'
      require 'timeout'

      first = ParallelTests.first_process?
      Timeout.timeout(5) { sleep 0.01 until File.exist?('second') } if first
      if !first && ENV['SCENARIO'] == 'pre_start'
        File.write('second', '')
        at_exit { sleep 1 }
        raise 'load error before TestSift'
      end
      if ENV['SCENARIO'] == 'late'
        Timeout.timeout(10) { sleep 0.01 until File.exist?('testsift_cache/last_run.json') } if first
        TestSift.start
        File.write('second', '') unless first
        RSpec.describe('late worker') { it('shared') {} }
        return
      end
      TestSift.start
      if first
        File.write('first', '')
        at_exit { ParallelTests.wait_for_other_processes_to_finish } if ENV['SCENARIO'] == 'cleanup'
        require_relative 'duplicates_spec'
      else
        if ENV['SCENARIO'] == 'fork'
          Process.wait(fork { exit 0 })
          raise 'child removed lock' unless File.exist?(TestSift.lock_file)
        end
        File.write('second', '')
        Timeout.timeout(5) { sleep 0.01 until File.exist?('first') }
        raise 'peer load error' if ENV['SCENARIO'] == 'load_error'
        RSpec.describe('peer') { it('works') {} }
      end
    RUBY
  end

  before do
    File.write(File.join(directory, 'duplicates_spec.rb'), <<~RUBY)
      require 'testsift'
      TestSift.start

      RSpec.describe 'parameterized examples' do
        numbers = ENV['ONLY_FIRST'] ? [1] : [1, 2]
        numbers.each do |n|
          it 'has the same description', duplicate: true, number: n do
            puts "ran duplicate \#{n}"
            raise 'second example failed' if n == 2 && ENV['FAIL_SECOND']
          end
        end
      end

      RSpec.describe 'flat group' do
        it('runs once') { puts 'ran flat' }
      end

      RSpec.describe 'nested group' do
        describe 'inner group' do
          it('runs once') { puts 'ran nested' }
        end
      end
    RUBY
  end

  after { FileUtils.remove_entry(directory) }

  def run_rspec(*args, spec: 'duplicates_spec.rb', **overrides)
    Bundler.with_unbundled_env do
      env = {
        'BUNDLE_GEMFILE' => gemfile_path,
        'TESTSIFT_FAIL_ON_DUPLICATES' => nil,
        'TESTSIFT_RUN_ALL_EXAMPLES' => nil,
        'ONLY_FIRST' => nil,
        'FAIL_SECOND' => nil
      }.merge(overrides)
      out, status = Open3.capture2e(env, 'bundle', 'exec', 'rspec', '--no-color', *args, spec, chdir: directory)
      [out.force_encoding('UTF-8').scrub, status.exitstatus]
    end
  end

  def cache(field)
    root = File.join(directory, 'testsift_cache')
    run_id = JSON.load_file(File.join(root, 'last_run.json')).fetch('run_id')
    JSON.load_file(File.join(root, run_id, "#{field}.json"))
  end

  def report
    JSON.load_file(File.join(directory, 'testsift_report', 'report.json'))
  end

  it 'runs each duplicate on both runs and reuses the cache for flat and nested examples' do
    cold, code = run_rspec
    expect(code).to eq(0), cold
    expect(cold).to include(warning, 'ran duplicate 1', 'ran duplicate 2', 'ran flat', 'ran nested',
                            '4 examples, 0 failures')
    expect(cache('all_examples').size).to eq(2)
    expect(cache('duplicate_examples').values.map(&:size)).to eq([2])

    warm, code = run_rspec
    expect(code).to eq(0), warm
    expect(warm).to include(warning, 'ran duplicate 1', 'ran duplicate 2', '2 examples, 0 failures')
    expect(cache('skipped_examples')).to match_array(cache('all_examples').keys)
    expect(report.fetch('summary')).to include('skipped_examples' => 2, 'interrupted_examples' => 0)
  end

  it 'runs both examples even when the cache already contains their identity' do
    _, code = run_rspec('ONLY_FIRST' => '1')
    expect(code).to eq(0)
    expect(cache('all_examples').size).to eq(3)

    out, code = run_rspec
    expect(code).to eq(0), out
    expect(out).to include('ran duplicate 1', 'ran duplicate 2', '2 examples, 0 failures')
    expect(cache('all_examples').size).to eq(2)
    expect(cache('skipped_examples').size).to eq(2)
    duplicate_id = cache('duplicate_examples').keys.fetch(0)
    keys = cache('duplicate_examples').fetch(duplicate_id).flat_map(&:keys)
    expect(keys & %w[execution_result run_reason]).to be_empty
    expect(cache('dependency')).not_to have_key(duplicate_id)
    expect(cache('examples_coverage')).not_to have_key(duplicate_id)
  end

  it 'respects RSpec tags without reusing a result from a different sibling' do
    first, code = run_rspec('--tag', 'number:1')
    expect(code).to eq(0), first
    expect(first).to include('ran duplicate 1', '1 example, 0 failures')

    second, code = run_rspec('--tag', 'number:2')
    expect(code).to eq(0), second
    expect(second).to include('ran duplicate 2', '1 example, 0 failures')
  end

  it 'does not reuse a shared helper result from a different host file' do
    File.write(File.join(directory, 'helper.rb'), <<~'RUBY')
      require 'testsift'
      TestSift.start
      def shared_case(host)
        it('works') { puts "ran host #{host}" }
      end
    RUBY
    %w[a b].each do |host|
      file = "#{host}_spec.rb"
      File.write(File.join(directory, file), <<~RUBY)
        require_relative 'helper'
        RSpec.describe('shared group') { shared_case('#{host}') }
      RUBY
      out, code = run_rspec(spec: file)
      expect(code).to eq(0), out
      expect(out).to include("ran host #{host}")
    end
    expect(cache('duplicate_examples').values.map(&:size)).to eq([2])
  end

  it 'preserves the RSpec failure code and reports a suite containing only duplicates' do
    File.write(File.join(directory, '.testsift'), 'TestSift.configure { fail_on_duplicates false }')
    out, code = run_rspec('--tag', 'duplicate', '--failure-exit-code', '42',
                          'TESTSIFT_FAIL_ON_DUPLICATES' => 'true', 'FAIL_SECOND' => '1')

    expect(code).to eq(42), out
    expect(out).to include(warning, 'second example failed', '2 examples, 1 failure')
    expect(cache('all_examples')).to be_empty
    expect(report.dig('reports', 'duplicate_examples')).to contain_exactly(include('count' => 2))
  end

  it 'lets the DSL silence the warning without suppressing duplicates' do
    File.write(File.join(directory, '.testsift'), 'TestSift.configure { fail_on_duplicates false }')
    out, code = run_rspec

    expect(code).to eq(0), out
    expect(out).not_to include(warning)
    expect(out).to include('ran duplicate 1', 'ran duplicate 2')
  end

  def run_selected_groups(scenario)
    %w[a b].each { |name| File.write(File.join(directory, "#{name}_spec.rb"), "require_relative 'setup'\n") }
    File.write(File.join(directory, 'setup.rb'), selected_group_setup)
    Bundler.with_unbundled_env { capture_selected_groups(scenario) }
  end

  def capture_selected_groups(scenario)
    env = { 'BUNDLE_GEMFILE' => gemfile_path, 'SCENARIO' => scenario, 'TESTSIFT_FAIL_ON_DUPLICATES' => 'true' }
    env['TESTSIFT_CACHE_RETENTION_LOCAL_COUNT'] = '1'
    log = File.join(directory, 'output')
    pid = Process.spawn(env, 'bundle', 'exec', 'parallel_rspec', '-n', '2', '--only-group', '1,2',
                        'a_spec.rb', 'b_spec.rb', chdir: directory, pgroup: true, out: log, err: %i[child out])
    _, status = Timeout.timeout(15) { Process.wait2(pid) }
    [File.read(log), status.exitstatus]
  rescue Timeout::Error
    Process.kill('KILL', -pid)
    Process.wait(pid)
    raise
  end

  it 'lets the first worker wait for its peers even when another worker starts first' do
    out, code = run_selected_groups('cleanup')
    expect(code).to eq(0), out
    expect(out.scan(warning).size).to eq(1)
    expect(cache('all_examples').size).to eq(3)
  end

  it 'keeps the parent worker registered when an inherited exit hook runs in a child' do
    skip 'fork is unavailable' unless Process.respond_to?(:fork)
    out, code = run_selected_groups('fork')
    expect(code).to eq(0), out
    expect(out.scan(warning).size).to eq(1)
    expect(cache('all_examples').size).to eq(3)
  end

  it 'preserves the load error and still reports the successful worker' do
    out, code = run_selected_groups('load_error')
    expect(code).to eq(1), out
    expect(out).to include('peer load error', warning)
    expect(cache('all_examples').size).to eq(2)
  end

  it 'merges the healthy cache when another worker never reaches TestSift.start' do
    out, code = run_selected_groups('pre_start')
    expect(code).to eq(1), out
    expect(out).to include('load error before TestSift', warning)
    expect(cache('all_examples').size).to eq(2)
  end

  it 'counts a shared identity even when one worker starts after the registration deadline' do
    out, code = run_selected_groups('late')
    expect(code).to eq(0), out
    expect(out.scan(warning).size).to eq(1)
    expect(cache('duplicate_examples').values.map(&:size)).to eq([2])
    expect(cache('all_examples')).to be_empty
    expect(Dir.glob(File.join(directory, 'testsift_cache', 'parallel_tests_*'))).to be_empty
  end

  it 'respects the warning setting on SQLite workers without a merged JSON report' do
    File.write(File.join(directory, 'other_spec.rb'), <<~RUBY)
      require 'testsift'
      TestSift.start
      RSpec.describe('another group') { it('works') {} }
    RUBY
    %w[true false].each do |setting|
      env = { 'BUNDLE_GEMFILE' => gemfile_path, 'TESTSIFT_STORAGE' => 'sqlite',
              'TESTSIFT_FAIL_ON_DUPLICATES' => setting }
      out, status = Bundler.with_unbundled_env do
        Open3.capture2e(env, 'bundle', 'exec', 'parallel_rspec', '-n', '2',
                        'duplicates_spec.rb', 'other_spec.rb', chdir: directory)
      end
      expect(status.exitstatus).to eq(0), out
      expect(out).to include('ran duplicate 1', 'ran duplicate 2')
      expect(out.scan(warning).size).to eq(setting == 'true' ? 1 : 0)
    end
  end

  it 'allows the environment to silence the warning without losing the report or examples' do
    File.write(File.join(directory, '.testsift'), 'TestSift.configure { fail_on_duplicates true }')
    out, code = run_rspec('TESTSIFT_FAIL_ON_DUPLICATES' => 'false')

    expect(code).to eq(0), out
    expect(out).not_to include(warning)
    expect(out).to include('ran duplicate 1', 'ran duplicate 2')
    expect(report.dig('reports', 'duplicate_examples')).to contain_exactly(include('count' => 2))
  end
end
# rubocop:enable RSpec/DescribeClass, RSpec/MultipleExpectations, RSpec/ExampleLength
