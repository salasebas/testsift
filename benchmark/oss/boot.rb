# frozen_string_literal: true

require 'English'
require 'json'

module OSSBenchmark
  module Boot
    START = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    PID = Process.pid
    TRACERS = {
      'testsift' => { gem: 'testsift', require: 'testsift', constant: 'TestSift' },
      'rspec-tracer' => { gem: 'rspec-tracer', require: 'rspec_tracer', constant: 'RSpecTracer' }
    }.freeze

    module FilterTiming
      private

      def compute_filter_decisions
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        super
      ensure
        Boot.record_filter_time(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
      end
    end

    # Both tracers prepend run_specs and pass the selected groups to RSpec via super.
    module BeforeSelection
      def run_specs(groups)
        Boot.begin_selection(RSpec.world.all_examples)
        super
      end
    end

    module AfterSelection
      def run_specs(groups)
        Boot.end_selection
        super.tap { Boot.completed }
      end
    end

    class ExecutedExamples
      attr_reader :examples

      def initialize
        @examples = []
      end

      def example_finished(notification)
        example = notification.example
        @examples << [example.id, example.execution_result.status.to_s]
      end
    end

    module_function

    def rspec_process?
      program = File.basename($PROGRAM_NAME)
      return true if program == 'rspec'

      program == 'bundle' && ARGV[0] == 'exec' && File.basename(ARGV[1].to_s) == 'rspec'
    end

    def start
      @allocations = GC.stat(:total_allocated_objects)
      @listener = ExecutedExamples.new
      @telemetry = { pid: Process.pid, test_env_number: ENV.fetch('TEST_ENV_NUMBER', nil), argv: ARGV.dup,
                     program: $PROGRAM_NAME, tracer: ENV.fetch('OSS_TRACER', nil),
                     coverage: ENV.fetch('OSS_COVERAGE', nil) }
      # Ruby runs exit hooks in reverse order. Record after the tracer persists its cache.
      at_exit { finish }
      require 'bundler/setup'
      start_coverage if @telemetry[:coverage]
      require 'rspec/core'
      RSpec::Core::Runner.prepend(AfterSelection)
      start_tracer if @telemetry[:tracer]
      RSpec::Core::Runner.prepend(BeforeSelection)
      listener = @listener
      RSpec.configure do |config|
        config.before(:suite) { config.reporter.register_listener(listener, :example_finished) }
      end
    end

    def start_coverage
      require 'coverage'
      Coverage.start(@telemetry.fetch(:coverage).split(',').to_h { |mode| [mode.to_sym, true] })
    end

    def start_tracer
      tracer = TRACERS.fetch(@telemetry.fetch(:tracer))
      require tracer.fetch(:require)
      spec = Gem.loaded_specs.fetch(tracer.fetch(:gem))
      @telemetry[:tracer_version] = spec.version.to_s
      @telemetry[:tracer_path] = spec.full_gem_path
      implementation = Object.const_get(tracer.fetch(:constant))
      implementation::Engine.prepend(FilterTiming)
      implementation.start
      @telemetry[:tracer_started] = !implementation.engine.nil?
    end

    def record_filter_time(seconds)
      @telemetry[:filter_seconds] = seconds
    end

    def begin_selection(examples)
      @examples = examples
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def end_selection
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started
      return unless @telemetry[:tracer_started]

      @telemetry[:rspec_filter_seconds] = elapsed
      @telemetry[:selection_seconds] = @telemetry.fetch(:filter_seconds) + elapsed
    end

    def completed
      @telemetry[:finished] = true
      @telemetry[:non_example_failure] = RSpec.world.non_example_failure
    end

    def identities
      key = @telemetry[:tracer] == 'testsift' ? :testsift_example_id : :rspec_tracer_example_id
      @examples.to_a.filter_map { |example| [example.id, example.metadata[key]] if example.metadata[key] }
    end

    def exit_status
      case $ERROR_INFO
      when nil then 0
      when SystemExit then $ERROR_INFO.status
      end
    end

    def finish
      return unless Process.pid == PID

      @telemetry.merge!(exit_status: exit_status, examples: @listener.examples,
                        identities: identities,
                        allocations: GC.stat(:total_allocated_objects) - @allocations,
                        elapsed_inside: Process.clock_gettime(Process::CLOCK_MONOTONIC) - START)
      File.write(File.join(ENV.fetch('OSS_RESULTS'), "process.#{Process.pid}.json"), JSON.generate(@telemetry))
    end
  end
end

OSSBenchmark::Boot.start if ENV['OSS_RESULTS'] && OSSBenchmark::Boot.rspec_process?
