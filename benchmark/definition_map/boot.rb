# frozen_string_literal: true

require_relative '../oss/boot'
require_relative 'collector'

module DefinitionMap
  module Boot
    MODES = %w[none class c_return current candidate record].freeze

    class Phases
      attr_reader :data

      def initialize
        @data = {}
      end

      def example_started(_notification)
        return if @started

        @started = now
        @data['boot_seconds'] = @started - OSSBenchmark::Boot::START
      end

      def stop(_notification)
        @data['examples_seconds'] = now - @started if @started
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    module_function

    def start(mode)
      raise "unknown mode #{mode}" unless MODES.include?(mode)

      trace(mode)
      attribute(mode) if %w[candidate record].include?(mode)
      phases = Phases.new
      RSpec.configure do |config|
        config.before(:suite) { config.reporter.register_listener(phases, :example_started, :stop) }
      end
      at_exit { save(mode, phases) if Process.pid == OSSBenchmark::Boot::PID }
    end

    def trace(mode)
      @events = 0
      case mode
      when 'class' then TracePoint.new(:class) { @events += 1 }.enable
      when 'c_return' then TracePoint.new(:c_return) { @events += 1 }.enable
      when 'candidate', 'record'
        Observed.definitions = Definitions.new(Dir.pwd)
        Observed.definitions.start
      end
    end

    def attribute(mode)
      TestSift::Engine.prepend(mode == 'record' ? Recorder : Candidate)
      TestSift::Tracker::LoadedFilesTracker.prepend(WithoutLoadedSet) if mode == 'candidate'
      RSpec.configure { |config| config.prepend_before { |example| Observed.begin_example(example) } }
    end

    def save(mode, phases)
      File.write(output('phases.json'), JSON.generate(phases.data.merge('mode' => mode, 'events' => @events)))
      File.write(output('record.json'), JSON.generate(record)) if mode == 'record'
    end

    def output(name) = File.join(ENV.fetch('OSS_RESULTS'), '..', name)

    def record
      prefix = "#{Dir.pwd}/"
      files = Coverage.peek_result.keys.select { |path| path.start_with?(prefix) }
      index = Hash.new { |hash, path| hash[path] = hash.size }
      examples = Observed.records.transform_values { |sets| sets.transform_values { |set| set.map { index[_1] } } }
      { loaded: files.map { index[_1] }, boot: (Observed.boot_files & files).map { index[_1] },
        examples: examples,
        paths: index.keys.map { _1.delete_prefix(prefix) } }
    end
  end
end

DefinitionMap::Boot.start(ENV.fetch('DEFINITION_MAP')) if ENV['OSS_RESULTS'] && OSSBenchmark::Boot.rspec_process?
