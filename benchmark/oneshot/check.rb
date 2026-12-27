# frozen_string_literal: true

require 'json'
require 'open3'
require 'tmpdir'
require 'stringio'
require_relative 'collector'
require_relative 'run' if $PROGRAM_NAME == __FILE__

module OneShot
  module Check
    SPEC = <<~RUBY_SPEC
      require_relative 'price'
      require_relative 'setup'

      RSpec.describe 'preloaded code' do
        context 'when used' do
          before { @value = setup_price }
          it('first') { expect(@value).to eq(42) }
          it('again') { expect(@value).to eq(42) }
        end

        context 'when unused' do
          it('control') { expect(1).to eq(1) }
        end
      end
    RUBY_SPEC

    module Observations
      def compute_diff(*)
        super.tap do |inputs|
          paths = inputs.map { |input| File.basename(input.path) } & %w[price.rb setup.rb]
          File.open('raw.jsonl', 'a') { |file| file.puts(JSON.generate(paths.sort)) }
        end
      end
    end

    module_function

    def invoke(mode, phase)
      env = { 'COLLECTOR' => mode, 'METRICS' => 'metrics.json', 'RAILS_ENV' => nil,
              'TESTSIFT_TRANSITIVE_LOAD_TRACKING' => 'false', 'ONESHOT_PROBE' => '1' }
      args = [RbConfig.ruby, '-I', File.expand_path('../../lib', __dir__)]
      args += ['-r', File.join(__dir__, 'boot.rb'), '-r', File.join(__dir__, 'check.rb')] unless mode == 'plain'
      result = "#{mode}-#{phase}.json"
      args += ['-S', 'rspec', '--order', 'defined', '--format', 'json', '--out', result]
      output, status = Open3.capture2e(env, *args, 'use_spec.rb')
      raise output unless File.file?(result)

      OneShot.results(result, status).values_at(:ids, :failures)
    end

    def attribution(mode)
      File.write('price.rb', "def price\n  42\nend\n")
      File.write('setup.rb', "def setup_price\n  price\nend\n")
      File.write('use_spec.rb', SPEC)
      ids, failures = invoke(mode, 'cold')
      raise 'missing examples' unless ids.size == 3 && failures.empty?

      raw = File.readlines('raw.jsonl').map { |line| JSON.parse(line) }
      File.write('price.rb', "def price\n  43\nend\n")
      _, oracle = invoke('plain', 'changed')
      raise 'unexpected oracle' unless oracle == ids.first(2)

      selected, failed = invoke(mode, 'changed')
      hits = %w[price.rb setup.rb]
      expected = { 'gitlab' => [[], [], []], 'resident' => [hits, [], []] }.fetch(mode, [hits, hits, []])
      raise "raw attribution changed: #{raw}" unless raw == expected
      unless selected == oracle.take(expected.count(hits)) && selected == failed
        raise "unexpected selection: #{selected}"
      end

      puts JSON.generate(mode: mode, raw: raw, selected: selected, missed: oracle - selected)
    end

    def modes
      File.write('.testsift', "TestSift.configure { coverage_modes :oneshot_lines }\n")
      require 'testsift'
      starts = []
      Coverage.singleton_class.prepend(Module.new do
        define_method(:start) do |**options|
          starts << options
          super(**options)
        end
      end)
      TestSift.start
      File.write('shape.rb', "def probe\n  1\nend\n")
      load File.expand_path('shape.rb')
      shape = Coverage.peek_result.fetch(File.expand_path('shape.rb'))
      values = TestSift::Tracker::CoverageAdapter.new(root: Dir.pwd).peek.fetch(File.expand_path('shape.rb'))
      puts JSON.generate(starts: starts, shape: shape, normalized: values)
      return if starts == [{ oneshot_lines: true }] && shape.keys == [:oneshot_lines] && values.nil?

      raise 'unexpected shape'
    end

    def keys
      path = File.expand_path('empty.rb')
      File.write(path, "\n")
      Coverage.start(oneshot_lines: true)
      load path
      empty = Coverage.result.fetch(path)
      raise 'keys unexpectedly imply execution' unless empty == { oneshot_lines: [] }

      puts JSON.generate(empty_file: empty)
    end

    def interrupted(mode)
      require 'testsift'
      OneShot.install(mode)
      RSpec.describe('interruption') { it('raises') { raise Interrupt } }
      RSpec::Core::Runner.run([], StringIO.new, StringIO.new)
      raise 'interrupt did not propagate'
    rescue Interrupt
      expected = mode == 'gitlab' ? :idle : :suspended
      raise 'leaked capture' unless Coverage.state == expected

      OneShot.collector.start
      OneShot.collector.finish
      raise 'stale capture' unless OneShot.collector.observations { true }.first.empty?
    end

    def owner(mode)
      require 'simplecov'
      SimpleCov.start { enable_coverage :branch }
      SimpleCov.at_exit { nil }
      path = File.expand_path('branch.rb')
      File.write(path, "def branch(x)\n  x ? 1 : 2\nend\nbranch(true)\n")
      load path
      before = Coverage.peek_result.fetch(path)
      raise 'missing branch counts' if before.fetch(:branches).empty?

      Collector.new(mode)
      raise 'accepted SimpleCov session'
    rescue RuntimeError => e
      raise unless e.message == 'Coverage already owned'
      raise 'SimpleCov modified' unless Coverage.running? && before == Coverage.peek_result.fetch(path)
    end

    def replaced(mode)
      collector = Collector.new(mode)
      collector.start
      Coverage.result
      Coverage.start(:all)
      collector.finish
      raise 'cleared replacement session'
    rescue RuntimeError => e
      raise unless e.message == 'Coverage owner changed' && Coverage.running?
    end

    def isolated(&block)
      Dir.mktmpdir('oneshot-check') do |dir|
        pid = fork { Dir.chdir(File.realpath(dir), &block) }
        raise 'probe failed' unless Process.wait2(pid).last.success?
      end
    end

    def run
      isolated { modes }
      isolated { keys }
      %w[lines gitlab resident counters].each { |mode| isolated { attribution(mode) } }
      %w[gitlab resident counters].each do |mode|
        isolated { interrupted(mode) }
        isolated { owner(mode) }
        isolated { replaced(mode) }
      end
      puts 'Interruption and ownership checks passed.'
    end
  end
end

OneShot::Check.run if $PROGRAM_NAME == __FILE__
TestSift::Tracker::CoverageAdapter.prepend(OneShot::Check::Observations) if ENV['ONESHOT_PROBE']
