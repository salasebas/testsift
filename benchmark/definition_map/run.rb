# frozen_string_literal: true

require 'digest'
require 'etc'
require 'optparse'
require 'set'
require 'time'

require_relative '../evidence/host'
require_relative 'mutants'
require_relative 'projects'
require_relative 'report'

module DefinitionMap
  class Campaign
    PHASES = %w[record mutants replay timing].freeze
    BATCH = 10
    DRIVER = %w[benchmark/definition_map benchmark/oss benchmark/evidence/host.rb lib].freeze
    # The first three start Coverage alone. They separate the TracePoint from TestSift.
    TIMING = { 'coverage' => ['none', true], 'coverage+class' => ['class', true],
               'coverage+c_return' => ['c_return', true], 'current' => ['current', false],
               'candidate' => ['candidate', false] }.freeze

    def initialize(options)
      @options = options
      @output = File.expand_path(options.fetch(:output), ROOT)
      raise "output already exists: #{@output}" if File.exist?(@output)

      FileUtils.mkdir_p(@output)
      @project = Project.new(options.fetch(:project), workdir: options.fetch(:workdir), output: @output,
                                                      seed: options.fetch(:seed), eager: options.fetch(:eager))
    end

    def run
      setup = @project.prepare
      write('metadata.json', metadata(setup))
      record
      phases = @options.fetch(:phases)
      # PostgreSQL copies a database only while nothing else uses it.
      @workers = @project.workers(@options.fetch(:jobs)) if phases.include?('mutants')
      %w[replay mutants timing].each { |phase| send(phase) if phases.include?(phase) }
      Report.new(@output).print
    ensure
      @project.stop
    end

    private

    def metadata(setup)
      { recorded_at: Time.now.utc.iso8601, options: @options, setup_seconds: setup,
        revision: git('rev-parse', 'HEAD'), dirty: !git('status', '--porcelain', '--', *DRIVER).empty?,
        driver: driver_files.to_h { |file| [file, Digest::SHA256.file(File.join(ROOT, file))] },
        commit: @project.spec.fetch('commit'), ruby: @project.workspace.ruby_description,
        suite: @project.spec.dig('suites', 'definitions'), load: load_average, **PerformanceEvidence::Host.description }
    end

    def git(*arguments) = PerformanceEvidence::Host.capture('git', '-C', ROOT, *arguments)

    def driver_files
      git('ls-files', '--cached', '--others', '--exclude-standard', '--', *DRIVER).lines(chomp: true)
        .grep(/\.(rb|yml)\z/)
    end

    def load_average = Float(PerformanceEvidence::Host.capture('uptime')[/averages?:\s+([\d.]+)/, 1])

    def record
      @project.workspace.reset
      base = Array.new(2) { |round| clean(sample("base-#{round}")) }
      recorded = clean(sample('record', mode: 'record'))
      runs = [*base, recorded].map { _1[:executed].sort }
      raise 'the suite is not repeatable' unless runs.uniq.one?

      @base = base.last
      write('base.json', @base)
      @record = JSON.load_file(File.join(@output, 'record', 'record.json'))
      write('constants_only.json', source_paths.select { MutantFinder.constants_only?(@project.checkout.path, _1) })
    end

    def clean(row)
      unless row[:complete] && row[:failed].empty? && row[:executed].any?
        raise "baseline failed: #{row[:failed].first(5)}"
      end

      row
    end

    def sample(name, checkout: @project.checkout, **arguments)
      checkout.run(File.join(@output, name), **arguments)
    end

    def mutants
      queue = batches
      lock = Mutex.new
      threads = @workers.each_with_index.map do |checkout, worker|
        Thread.new do
          while (batch = lock.synchronize { queue.shift })
            rows = judge(checkout, "mutants/#{worker}", batch)
            lock.synchronize { rows.each { append('mutants.jsonl', _1) } }
          end
        end
      end
      threads.each(&:join)
    ensure
      threads&.each(&:kill)&.each(&:join)
    end

    # Files no example ran rarely break one. Edit several of them together and
    # test each edit alone only when the batch changes a result.
    def batches
      executed, idle = sampled_mutants.partition { |mutant| executed_paths.include?(mutant.path) }
      executed.each_slice(1).to_a + idle.each_slice(BATCH).to_a
    end

    def judge(checkout, directory, batch)
      runs = [edited_run(checkout, directory, batch)]
      return batch.map { |mutant| verdict(mutant, runs) } if unchanged?(runs.first)
      return batch.flat_map { |mutant| judge(checkout, directory, [mutant]) } if batch.size > 1

      # Repeat the run so a flaky example cannot count as a missed failure.
      runs << edited_run(checkout, directory, batch)
      [verdict(batch.first, runs)]
    end

    def unchanged?(run)
      run[:complete] && run[:failed].empty? && run[:executed].sort == @base[:executed].sort
    end

    def edited_run(checkout, directory, batch)
      restore = batch.map { |mutant| checkout.edit(mutant.path) { |source| mutant.apply(source) } }
      sample(directory, checkout: checkout, quiet: true, timeout: 30 + (@base[:wall_seconds] * 10))
    ensure
      restore&.reverse_each(&:call)
    end

    def verdict(mutant, runs)
      failures = runs.map { |run| run[:failed].sort }
      { **mutant.to_h.except(:text),
        executed: executed_paths.include?(mutant.path),
        complete: runs.all? { _1[:complete] },
        missing: (@base[:executed] - runs.first[:executed]).size,
        failed: failures.reduce(:&),
        unstable: failures.uniq.size > 1 }
    end

    def executed_paths
      @executed_paths ||= @record.fetch('examples').values.flat_map { _1.fetch('coverage') }.uniq
        .to_set { @record.fetch('paths')[_1] }
    end

    def source_paths
      @record.fetch('loaded').map { @record.fetch('paths')[_1] }.reject { _1.end_with?('_spec.rb') }.sort
    end

    # The same number of edits for each kind, half in files some example ran.
    def sampled_mutants
      random = Random.new(@options.fetch(:seed))
      all = source_paths.flat_map { |path| MutantFinder.scan(@project.checkout.path, path).mutants }
      all.group_by { |mutant| [mutant.kind, executed_paths.include?(mutant.path)] }.values.flat_map do |group|
        picked = Set.new
        group.shuffle(random: random).lazy.select { |mutant| valid?(mutant) && picked.add?(mutant.path) }
          .first(@options.fetch(:mutants))
      end
    end

    def valid?(mutant)
      source = File.binread(File.join(@project.checkout.path, mutant.path))
      changed = mutant.apply(source)
      changed != source && Prism.parse(changed.force_encoding(Encoding::UTF_8)).success?
    end

    # Runs both selectors for real on upstream commits and the corpus fault.
    def replay
      caches = %w[current candidate].to_h do |mode|
        @project.checkout.clear_cache
        clean(sample("replay/prime-#{mode}", mode: mode))
        directory = File.join(@output, 'replay', "cache-#{mode}")
        @project.checkout.save_cache(directory)
        [mode, directory]
      end
      edits.each { |name, edit| replay_edit(name, edit, caches) }
    end

    def edits
      changes = @project.spec.fetch('changes').to_h do |change|
        diff, paths = @project.workspace.patch_for(change)
        file = File.join(@output, "#{change.fetch('name')}.patch")
        File.write(file, diff)
        [change.fetch('name'), -> { @project.workspace.apply_patch(file, paths) }]
      end
      fault = @project.spec.fetch('fault').values_at('path', 'from', 'to')
      changes.merge('fault' => -> { @project.workspace.replace(*fault) })
    end

    def replay_edit(name, edit, caches)
      edit.call
      oracle = sample("replay/#{name}-oracle")
      caches.each do |mode, cache|
        @project.checkout.restore_cache(cache)
        row = sample("replay/#{name}-#{mode}", mode: mode)
        append('replay.jsonl', name: name, mode: mode, complete: oracle[:complete] && row[:complete],
                               total: oracle[:executed].size, selected: row[:executed].size,
                               failed: oracle[:failed].size, missed: oracle[:failed] - row[:executed])
      end
    ensure
      @project.workspace.reset
    end

    def timing
      @options.fetch(:rounds).times do |round|
        TIMING.to_a.rotate(round).each do |name, (mode, coverage)|
          @project.workspace.reset
          row = clean(sample("timing/#{round}-#{name}", mode: mode, coverage: coverage))
          append('timing.jsonl', round: round, name: name, load: load_average,
                                 examples: row[:executed].size, wall_seconds: row[:wall_seconds], **row[:phases])
        end
      end
    end

    def write(name, data) = File.write(File.join(@output, name), JSON.pretty_generate(data))

    def append(name, row)
      File.open(File.join(@output, name), 'a') { |file| file.puts(JSON.generate(row)) }
    end
  end

  def self.main(arguments)
    options = { project: 'rubocop', phases: Campaign::PHASES, mutants: 10, jobs: [Etc.nprocessors / 3, 1].max,
                rounds: 3, seed: 30_031, eager: false, workdir: '/var/tmp/testsift-definitions',
                output: "tmp/definitions/#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}" }
    parser.parse!(arguments, into: options)
    options[:workdir] = File.expand_path(options[:workdir])
    Campaign.new(options).run
  end

  def self.parser
    OptionParser.new do |flags|
      flags.banner = 'Usage: task benchmark:definitions -- [options]'
      flags.on('--project NAME', CORPUS.keys)
      flags.on('--phases LIST', Array, Campaign::PHASES.join(','))
      flags.on('--mutants N', Integer, 'edits of each kind, in files some example ran and again in files none ran')
      flags.on('--jobs N', Integer, 'parallel edited runs')
      flags.on('--rounds N', Integer, 'timing rounds')
      flags.on('--seed N', Integer)
      flags.on('--eager', 'set CI=1, which makes both Rails projects load every class at boot')
      flags.on('--workdir PATH')
      flags.on('--output PATH')
    end
  end
end

DefinitionMap.main(ARGV) if $PROGRAM_NAME == __FILE__
