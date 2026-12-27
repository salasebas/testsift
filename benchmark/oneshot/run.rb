# frozen_string_literal: true

require 'tmpdir'
require_relative '../evidence/run'
require_relative '../oss/workspace'

module OneShot
  ROOT = File.expand_path('../..', __dir__)
  RUBOCOP = YAML.safe_load_file(File.join(ROOT, 'benchmark/oss/corpus.yml')).fetch('projects').fetch('rubocop')
  MODES = %w[plain lines branches gitlab resident counters].freeze
  GEM_MODES = %w[crystalball crystalball-oneshot crystalball-oneshot-only].freeze
  SUITES = { 'rails' => MODES, 'rubocop' => MODES + GEM_MODES }.freeze

  def self.results(path, status)
    data = JSON.load_file(path)
    verify_summary(data.fetch('summary'), status, path)
    examples = data.fetch('examples')
    ids = examples.map { |example| example.fetch('id') }
    failures = examples.filter_map { |example| example.fetch('id') if example.fetch('status') == 'failed' }
    raise "duplicate RSpec IDs in #{path}" unless ids.uniq == ids

    { ids: ids.sort, failures: failures.sort }
  end

  def self.verify_summary(summary, status, path)
    raise "suite error in #{path}" unless summary.fetch('errors_outside_of_examples_count').zero?
    raise "pending examples in #{path}" unless summary.fetch('pending_count').zero?
    raise "unexpected exit in #{path}" unless status.exitstatus == (summary.fetch('failure_count').zero? ? 0 : 1)
  end

  class Campaign
    def initialize(output, work)
      @output = File.expand_path(output)
      raise "output already exists: #{@output}" if File.exist?(@output)

      FileUtils.mkdir_p(@output)
      @work = File.expand_path(work)
    end

    def rails
      @suite = 'rails'
      @args = []
      @path = File.join(@output, 'source', 'spec/fixtures/rails_app')
      archive = File.join(@output, 'source.tar')
      system('git', 'archive', "--output=#{archive}", 'HEAD', 'spec/fixtures/rails_app', exception: true)
      FileUtils.mkdir_p(File.join(@output, 'source'))
      system('tar', 'xf', archive, '-C', File.join(@output, 'source'), exception: true)
      gemfile = File.join(@path, 'Gemfile')
      File.write(gemfile, File.read(gemfile).sub('path: "../../.."', "path: #{ROOT.inspect}"))
      FileUtils.cp(File.join(ROOT, 'spec/fixtures/rails_app/Gemfile.lock'), @path)
      @env = { 'BUNDLE_GEMFILE' => gemfile, 'RAILS_ENV' => 'test', 'TESTSIFT_FIXTURE_NO_SIMPLECOV' => '1' }
      system(@env, 'bundle', 'exec', 'rails', 'db:test:prepare', chdir: @path, exception: true)
      campaign('app/services/feature_flags.rb', '== true', '== false')
    end

    def rubocop
      @suite = 'rubocop'
      gems = <<~GEMS
        gem 'testsift', path: #{ROOT.inspect}, require: false
        gem 'gitlab-crystalball', '= 1.1.3', require: false
      GEMS
      workspace = OSSBenchmark::Workspace.new(
        RUBOCOP.merge('name' => @suite),
        runner: RUBOCOP.dig('runners', 'rspec'), workdir: @work,
        gem_source: gems, log: File.join(@output, 'setup.log')
      )
      workspace.prepare(lockfile_replay: nil, docker_host: nil)
      @path = workspace.path
      @env = workspace.env
      @args = RUBOCOP.dig('suites', 'smoke')
      campaign(*RUBOCOP.fetch('fault').values_at('path', 'from', 'to'))
    ensure
      workspace.reset if workspace && @path == workspace.path
    end

    def campaign(file, from, to)
      source = File.join(@path, file)
      original = File.binread(source)
      raise 'ambiguous fault' unless original.scan(from).size == 1

      changed = original.sub(from, to)
      @all = @oracle = nil
      6.times do |round|
        SUITES.fetch(@suite).rotate(round).each do |mode|
          PerformanceEvidence::OUTPUTS.each { |name| FileUtils.rm_rf(File.join(@path, name)) }
          File.binwrite(source, original)
          cold = invoke(round, mode, 'cold')
          File.binwrite(source, changed)
          fault = invoke(round, mode, 'changed')
          validate(mode, cold, fault)
          [cold, fault].each { |row| save(row) }
        end
      end
    ensure
      File.binwrite(source, original) if original
    end

    def command(round, mode, phase, directory)
      env = @env.merge('COLLECTOR' => mode, 'METRICS' => File.join(directory, 'metrics.json'),
                       'PROFILE' => round.zero? ? '1' : nil, 'COVERAGE' => 'false')
      env['TESTSIFT'] = mode == 'plain' ? '0' : '1' if @suite == 'rails'
      crystalball = GEM_MODES.include?(mode)
      if crystalball
        env['CRYSTALBALL_EXECUTION_MAP_PATH'] = File.join(@output, "#{round}-#{mode}.yml")
        env['CRYSTALBALL_LOG_FILE'] = File.join(directory, 'crystalball.log')
        env['CRYSTALBALL'] = 'true' if phase == 'cold'
      end
      [env, arguments(mode, directory, predict: crystalball && phase == 'changed')]
    end

    def arguments(mode, directory, predict:)
      args = %w[bundle exec]
      args += ['ruby', '-r', File.join(__dir__, 'boot.rb'), '-S'] unless mode == 'plain'
      args += [predict ? 'crystalball' : 'rspec', '--seed', '30031', '--format', 'json',
               '--out', File.join(directory, 'rspec.json')]
      args + (predict ? ['-I', 'spec', '--default-path', directory] : @args)
    end

    def invoke(round, mode, phase)
      name = [@suite, round, mode, phase].join('-')
      directory = File.join(@output, name)
      Dir.mkdir(directory)
      env, args = command(round, mode, phase, directory)
      timing = File.join(directory, 'time.txt')
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      output, status = Open3.capture2e(env, *PerformanceEvidence::Host.timed(args, timing),
                                       chdir: @path, unsetenv_others: @suite == 'rubocop')
      wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      File.write(File.join(directory, 'output.log'), output)
      stats = mode == 'plain' ? {} : JSON.load_file(env.fetch('METRICS'))
      row = OneShot.results(File.join(directory, 'rspec.json'), status)
      if GEM_MODES.include?(mode)
        row[:map_bytes] = map_size(env.fetch('CRYSTALBALL_EXECUTION_MAP_PATH'))
      elsif mode != 'plain'
        verify_cache
      end
      warn "#{name} #{wall.round(3)}s selected=#{row[:ids].size} failed=#{row[:failures].size}"
      row.merge(suite: @suite, round: round, mode: mode, phase: phase, seconds: wall,
                snapshots: stats, **PerformanceEvidence::Host.resources(timing))
    end

    def map_size(map)
      metadata = YAML.safe_load_file(map, permitted_classes: [Symbol])
      raise 'wrong execution map revision' unless metadata.fetch(:commit) == RUBOCOP.fetch('commit')

      File.size(map)
    end

    def verify_cache
      cache = File.join(@path, 'testsift_cache')
      run = JSON.load_file(File.join(cache, 'last_run.json')).fetch('run_id')
      count = JSON.load_file(File.join(cache, run, 'all_examples.json')).size
      raise "incomplete cache: #{count} of #{@all.size}" unless count == @all.size
    end

    def oracle(cold, fault)
      raise 'invalid oracle' unless fault[:ids] == cold[:ids] && fault[:failures].any?

      @all ||= cold[:ids]
      @oracle ||= fault[:failures]
      raise 'unstable oracle' unless @oracle == fault[:failures]
    end

    def validate(mode, cold, fault)
      raise 'cold run failed' unless cold[:failures].empty?

      oracle(cold, fault) if mode == 'plain'
      raise 'incomplete recording' unless cold[:ids] == @all
      raise 'unexpected examples' unless (fault[:ids] - @all).empty?
      raise 'failure mismatch' unless fault[:failures] == (@oracle & fault[:ids])

      fault[:missed] = @oracle - fault[:ids]
      raise 'baseline missed failures' if %w[lines branches].include?(mode) && fault[:missed].any?
    end

    def save(row)
      File.open(File.join(@output, 'runs.jsonl'), 'a') { |file| file.puts(JSON.generate(row)) }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  require_relative 'report'
  output = ARGV.fetch(0) { "tmp/oneshot-#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}" }
  work = ARGV.fetch(1, File.join(Dir.tmpdir, 'testsift-oneshot'))
  warn "Results in #{output}, RuboCop workspace in #{work}"
  runner = OneShot::Campaign.new(output, work)
  runner.rails
  runner.rubocop
  OneShot::Report.table(File.join(output, 'runs.jsonl'))
end
