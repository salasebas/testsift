# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'

require_relative '../evidence/host'
require_relative 'validation'

module OSSBenchmark
  class ProjectRun
    attr_reader :state

    def initialize(runner, workspace, directory)
      @runner = runner
      @options = runner.options
      @workspace = workspace
      @spec = workspace.spec
      @directory = directory
      @oracles = {}
      @seeds = {}
      @patches = {}
      @state = { oracles: @oracles, seeds: {} }
    end

    def execute(&record)
      @record = record
      preflight
      oracles
      tracers = tracer_cases.empty? ? [] : @options.fetch(:tracers).select { |tracer| primed?(tracer) }
      rounds(cells(tracers))
    ensure
      @workspace.reset
    end

    def cells(tracers)
      variants = tracer_cases.flat_map do |kase|
        case kase
        when 'changed' then changes.map { |change| [kase, change.fetch('name')] }
        when 'fault' then [[kase, 'fault']]
        else [[kase, nil]]
        end
      end
      controls = (@options.fetch(:cases) & CONTROL_CASES).map { |kase| [kase, nil, nil] }
      controls |= [['plain', nil, nil]] unless controls.empty?
      controls |= variants.map { |_, variant| ['plain', nil, variant] }
      controls + tracers.product(variants).map { |tracer, (kase, variant)| [kase, tracer, variant] }
    end

    def measurements(directory, tracer, previous_manifest: nil)
      processes = Dir.glob(File.join(directory, 'results', 'process.*.json')).map { |path| JSON.load_file(path) }
      examples = processes.flat_map { |process| process.fetch('examples') }
      File.write(File.join(directory, 'examples.json'), JSON.generate(examples))
      resources(directory).merge(
        processes: processes.map { |process| worker_summary(process) },
        selection_seconds: selection_time(processes),
        executed: examples.size, unique_executed: examples.map(&:first).uniq.size,
        failures: examples.select { |_, status| status == 'failed' }.map(&:first).sort,
        allocations: processes.sum { |process| process.fetch('allocations', 0) },
        **cache_measurements(tracer, processes, previous_manifest)
      )
    end

    private

    def tracer_cases
      @options.fetch(:cases) & TRACER_CASES
    end

    def changes
      selected = @options[:changes]
      @spec.fetch('changes').select { |change| selected.nil? || selected.include?(change.fetch('name')) }
    end

    def preflight
      runs = Array.new(2) { |index| sample('plain', nil, nil, round: "preflight-#{index}") }
      runs.each do |row|
        raise EvidenceError, "plain baseline is not passing: #{row.fetch(:errors).join('; ')}" unless row[:valid]
        raise EvidenceError, "plain baseline fails: #{row.fetch(:failures).first(10)}" unless row[:failures].empty?
      end
      raise EvidenceError, 'plain baseline discovered no examples' if runs.first.fetch(:executed).zero?
      raise EvidenceError, 'plain baseline is not repeatable' unless runs.map { Validation.executed_ids(_1) }.uniq.one?

      @oracles['base'] = oracle(runs.first)
    end

    def oracles
      if tracer_cases.include?('changed')
        changes.each { |change| @oracles[change.fetch('name')] = oracle(valid_oracle(change.fetch('name'))) }
      end
      return unless tracer_cases.include?('fault')

      row = valid_oracle('fault')
      raise EvidenceError, 'fault did not fail the independent plain run' if row.fetch(:failures).empty?

      @oracles['fault'] = oracle(row)
    end

    def valid_oracle(variant)
      row = sample('plain', nil, variant, round: 'oracle')
      raise EvidenceError, "#{variant} oracle is incomplete: #{row.fetch(:errors).join('; ')}" unless row[:valid]

      raise EvidenceError, "#{variant} oracle discovered no examples" if row.fetch(:executed).zero?

      row
    end

    def oracle(row)
      { ids: Validation.executed_ids(row), failures: row.fetch(:failures), total: row.fetch(:executed) }
    end

    def primed?(tracer)
      row = sample('full', tracer, nil, round: 'prime')
      return false unless row[:valid]

      seed = File.join(@directory, 'seeds', tracer)
      FileUtils.mkdir_p(seed)
      TRACERS.fetch(tracer).fetch(:outputs).each do |relative|
        source = File.join(@workspace.path, relative)
        FileUtils.cp_r(source, seed) if File.exist?(source)
      end
      @seeds[tracer] = seed
      @state[:seeds][tracer] = { path: seed, identity: identity(seed), cache_examples: row.fetch(:cache_examples) }
      true
    end

    def rounds(cells)
      random = Random.new(@options.fetch(:seed))
      order = 0
      @options.fetch(:repetitions).times do |round|
        cells.shuffle(random: random).each do |kase, tracer, variant|
          order += 1
          sample(kase, tracer, variant, round: round, order: order)
        end
      end
    end

    def sample(kase, tracer, variant, round:, order: nil)
      @workspace.reset
      restore_seconds = restore_seed(kase, tracer)
      mutate(kase, tracer, variant)
      directory = File.join(@directory, 'runs', [kase, tracer, variant, round].compact.join('-'))
      FileUtils.mkdir_p(File.join(directory, 'results'))
      row = invoke(kase, tracer, variant, directory)
      row.merge!(round: round, order: order, external_seed_restore_seconds: restore_seconds)
      Validation.new(row, @oracles[variant || 'base'], processes: @runner.expected_processes(@spec),
                                                       tracer_version: tracer_version(tracer)).apply
      row.delete(:skipped_ids)
      row.delete(:duplicate_ids)
      @record.call(row)
      announce(row)
      row
    end

    def announce(row)
      state = row[:valid] ? '' : " INVALID #{row[:errors].join('; ')}"
      warn format('%<project>s %<round>s %<case>s %<tracer>s %<variant>s: %<wall>.1fs %<executed>d examples%<state>s',
                  project: @workspace.name, round: row[:round], case: row[:case], tracer: row[:tracer] || '-',
                  variant: row[:variant] || '-', wall: row[:wall_seconds], executed: row[:executed], state: state)
    end

    def tracer_version(tracer)
      case tracer
      when 'testsift' then @runner.testsift
      when 'rspec-tracer' then { source: 'rubygems', version: RSPEC_TRACER_VERSION }
      end
    end

    def restore_seed(kase, tracer)
      return 0.0 unless tracer && kase != 'full'

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      seed = @seeds.fetch(tracer)
      Dir.children(seed).each { |entry| FileUtils.cp_r(File.join(seed, entry), @workspace.path) }
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    def mutate(kase, tracer, variant)
      if variant == 'fault'
        fault = @spec.fetch('fault')
        @workspace.replace(fault.fetch('path'), fault.fetch('from'), fault.fetch('to'))
      elsif variant
        @workspace.apply_patch(*patch(changes.find { |change| change.fetch('name') == variant }))
      elsif kase == 'invalidated'
        @workspace.append(TRACERS.fetch(tracer).fetch(:config), INVALIDATION)
      end
    end

    def patch(change)
      @patches[change.fetch('name')] ||= begin
        diff, paths = @workspace.patch_for(change)
        path = File.join(@directory, 'patches', "#{change.fetch('name')}.patch")
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, diff)
        [path, paths]
      end
    end

    def invoke(kase, tracer, variant, directory)
      @workspace.verify_ports
      env = { 'RUBYOPT' => "-r#{BOOT}", 'OSS_RESULTS' => File.join(directory, 'results'),
              'OSS_TRACER' => tracer, 'OSS_COVERAGE' => kase == 'coverage_control' ? COVERAGE_MODES : nil }
      sample_env = @workspace.sample_env(directory, env)
      argv = Host.timed(command, File.join(directory, 'time.txt'))
      previous_manifest = File.stat(cache_manifest(tracer)) if tracer && kase != 'full'
      started = clocks
      output, status = Open3.capture2e(sample_env, *argv, chdir: @workspace.path, unsetenv_others: true)
      wall, total = clocks.zip(started).map { |now, before| now - before }
      File.write(File.join(directory, 'output.log'), output)
      measurements(directory, tracer, previous_manifest: previous_manifest).merge(
        project: @workspace.name, suite: @options.fetch(:suite), case: kase, tracer: tracer, variant: variant,
        command: argv, env: @workspace.project_env.merge(env.compact, sample_env.slice('HOME')),
        exit_code: status.exitstatus, wall_seconds: wall, slept_seconds: total - wall, artifact_directory: directory
      )
    end

    # clock_gettime(3): the first clock stops while the host sleeps, the second
    # keeps counting (macOS CLOCK_UPTIME_RAW/CLOCK_MONOTONIC, Linux
    # CLOCK_MONOTONIC/CLOCK_BOOTTIME).
    def clocks
      awake, total = Host.platform == :macos ? %i[CLOCK_UPTIME_RAW CLOCK_MONOTONIC] : %i[CLOCK_MONOTONIC CLOCK_BOOTTIME]
      [Process.const_get(awake), Process.const_get(total)].map { |clock| Process.clock_gettime(clock) }
    end

    def command
      runner = @runner.runner(@spec)
      substitutions = { '{seed}' => @options.fetch(:seed).to_s, '{workers}' => runner.fetch('workers').to_s }
      runner.fetch('command').map { |part| part.gsub(/\{\w+\}/) { |key| substitutions.fetch(key) } } +
        @spec.fetch('suites').fetch(@options.fetch(:suite))
    end

    def worker_summary(process)
      failures = process.fetch('examples').count { |_, status| status == 'failed' }
      process.except('examples', 'identities').merge('failures' => failures)
    end

    def selection_time(processes)
      times = processes.map { |process| process['selection_seconds'] }
      times.sum if times.any? && times.all?
    end

    def resources(directory)
      time = File.join(directory, 'time.txt')
      File.exist?(time) ? Host.resources(time) : {}
    end

    def cache_manifest(tracer)
      File.join(@workspace.path, TRACERS.fetch(tracer).fetch(:outputs).first, 'last_run.json')
    end

    def cache_measurements(tracer, processes, previous_manifest)
      return { cache_bytes: 0, report_bytes: 0, cache_examples: nil, duplicate_examples: nil } unless tracer

      identities = processes.flat_map { |process| process.fetch('identities') }
      cache, report, coverage = TRACERS.fetch(tracer).fetch(:outputs).map { |dir| File.join(@workspace.path, dir) }
      { cache_bytes: bytes(cache), report_bytes: bytes(report) + bytes(coverage),
        **cache_contents(cache, identities, previous_manifest) }
    end

    def cache_contents(cache, identities, previous_manifest)
      manifest = File.join(cache, 'last_run.json')

      # Both JSON backends commit last_run.json by atomic rename, even for an unchanged run ID.
      if previous_manifest && File.stat(manifest).ino == previous_manifest.ino
        return { cache_examples: 0, skipped_ids: [], cache_error: 'tracer did not replace the restored manifest' }
      end

      run = File.join(cache, JSON.load_file(manifest).fetch('run_id'))
      read_selection(run, identities)
    rescue Errno::ENOENT, JSON::ParserError, KeyError => e
      { cache_examples: 0, skipped_ids: [], cache_error: e.message }
    end

    def read_selection(run, identities)
      duplicates = JSON.load_file(File.join(run, 'duplicate_examples.json'))
      tracked = identities.to_set(&:last) - duplicates.keys
      cache_error = check_selection_files(run, tracked)
      stored = JSON.load_file(File.join(run, 'all_examples.json')).keys.to_set
      skipped = JSON.load_file(File.join(run, 'skipped_examples.json')).to_set
      { cache_examples: stored.size, missing_cache_examples: (tracked - stored).size, cache_error: cache_error,
        duplicate_examples: duplicates.values.sum(&:size),
        duplicate_ids: duplicates.values.flatten.filter_map { |entry| entry['rspec_id'] },
        skipped_ids: identities.filter_map { |id, key| id if skipped.include?(key) && !duplicates.key?(key) } }
    end

    def check_selection_files(run, tracked)
      %w[reverse_dependency failed_examples pending_examples interrupted_examples flaky_examples
         wsi_snapshot env_snapshot env_dependency].each { |field| JSON.load_file(File.join(run, "#{field}.json")) }
      dependencies = JSON.load_file(File.join(run, 'dependency.json'))
      unless dependencies.is_a?(Hash) && tracked.all? { |id| dependencies[id].is_a?(Array) }
        return 'dependency.json lacks dependencies for current examples'
      end

      paths = tracked.each_with_object(Set.new) { |id, set| set.merge(dependencies.fetch(id)) }
      check_file_metadata(run, paths)
    end

    def check_file_metadata(run, paths)
      files = JSON.load_file(File.join(run, 'all_files.json'))
      return if files.is_a?(Hash) && paths.all? { |path| recorded_file?(files[path], path) }

      'all_files.json lacks metadata for current dependencies'
    end

    def recorded_file?(file, path)
      file.is_a?(Hash) && file['file_name'] == path && file['digest'].is_a?(String) && !file['digest'].empty?
    end

    def files(directory)
      Dir.glob(File.join(directory, '**', '*'), File::FNM_DOTMATCH).select { |path| File.file?(path) }.sort
    end

    def bytes(directory)
      files(directory).sum { |path| File.size(path) }
    end

    def identity(directory)
      Digest::SHA256.hexdigest(files(directory).map do |path|
        "#{path.delete_prefix(directory)} #{Digest::SHA256.file(path)}"
      end.join("\n"))
    end
  end
end
