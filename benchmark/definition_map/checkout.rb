# frozen_string_literal: true

require 'English'
require 'fileutils'
require 'json'
require 'timeout'

require_relative '../oss/workspace'

module DefinitionMap
  ROOT = File.expand_path('../..', __dir__)
  BOOT = File.join(__dir__, 'boot.rb')
  OUTPUTS = OSSBenchmark::TRACERS.fetch('testsift').fetch(:outputs)

  # A runnable source tree. Each sample writes its results outside the tree.
  class Checkout
    # Formatting thousands of failures can take minutes, so edited runs skip it.
    QUIET = %w[--format RSpec::Core::Formatters::BaseFormatter].freeze

    attr_reader :path

    def initialize(path, env:, command:)
      @path = path
      @env = env
      @command = command
    end

    def run(directory, mode: 'none', coverage: false, quiet: false, timeout: 900)
      results = File.join(directory, 'results')
      FileUtils.rm_rf(directory)
      FileUtils.mkdir_p([results, File.join(directory, 'home')])
      tracer = 'testsift' if %w[current candidate record].include?(mode)
      env = @env.merge('RUBYOPT' => "-r#{BOOT}", 'OSS_RESULTS' => results, 'DEFINITION_MAP' => mode,
                       'HOME' => File.join(directory, 'home'), 'OSS_TRACER' => tracer,
                       'OSS_COVERAGE' => coverage ? 'lines' : nil).compact
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      wait(env, *@command, *(quiet ? QUIET : []), chdir: path, unsetenv_others: true,
                                                  %i[out err] => File.join(directory, 'output.log'), timeout: timeout)
      wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      sample(directory, results).merge(wall_seconds: wall)
    end

    def clear_cache
      OUTPUTS.each { |name| FileUtils.rm_rf(File.join(path, name)) }
    end

    def save_cache(directory)
      FileUtils.mkdir_p(directory)
      FileUtils.cp_r(File.join(path, OUTPUTS.first), directory)
    end

    def restore_cache(directory)
      clear_cache
      FileUtils.cp_r(File.join(directory, OUTPUTS.first), path)
    end

    # Returns a proc that restores the file.
    def edit(relative)
      file = File.join(path, relative)
      original = File.binread(file)
      File.binwrite(file, yield(original))
      proc { File.binwrite(file, original) }
    end

    # Copy-on-write where the filesystem supports it. node_modules is shared.
    def clone(target, env)
      FileUtils.mkdir_p(target)
      entries = Dir.children(path) - ['node_modules', *OUTPUTS]
      flags = RUBY_PLATFORM.include?('darwin') ? %w[-Rc] : %w[-R --reflink=auto]
      wait('cp', *flags, *entries.map { File.join(path, _1) }, target)
      raise "copying to #{target} failed" unless $CHILD_STATUS&.success?

      modules = File.join(path, 'node_modules')
      File.symlink(modules, File.join(target, 'node_modules')) if File.exist?(modules)
      Checkout.new(target, env: @env.merge(env), command: @command)
    end

    private

    # Leaves no process behind, even when a signal or a killed thread interrupts it.
    def wait(*command, timeout: 900, **options)
      pid = Process.spawn(*command, pgroup: true, **options)
      Timeout.timeout(timeout) { Process.wait(pid) }
      pid = nil
    rescue Timeout::Error
      nil
    ensure
      stop(pid) if pid
    end

    def stop(pid)
      Process.kill(:KILL, -pid)
      Process.wait(pid)
    end

    def sample(directory, results)
      process = Dir[File.join(results, 'process.*.json')].map { JSON.load_file(_1) }
      phases = File.join(directory, 'phases.json')
      return { complete: false, executed: [], failed: [] } unless process.one? && process.first['finished']

      examples = process.first.fetch('examples')
      { complete: !process.first['non_example_failure'], executed: examples.map(&:first),
        failed: examples.filter_map { |id, status| id if status == 'failed' },
        phases: File.exist?(phases) ? JSON.load_file(phases) : {} }
    end
  end
end
