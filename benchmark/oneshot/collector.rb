# frozen_string_literal: true

# Adapted from GitLab Crystalball's OneshotCoverageStrategy (MIT, see CRYSTALBALL-LICENSE).
require 'coverage'
require 'set'

module OneShot
  class Collector
    def initialize(mode)
      raise 'Coverage already owned' unless Coverage.state == :idle

      @restart = mode == 'gitlab'
      @field = mode == 'counters' ? :lines : :oneshot_lines
      @loaded = Set.new
      watch_ownership
      return if @restart

      Coverage.setup(@field => true)
      @owned = true
    end

    def start
      if @restart
        raise 'Coverage already owned' unless Coverage.state == :idle

        Coverage.start(oneshot_lines: true)
        @owned = true
      else
        check_owner
        Coverage.resume
      end
      @active = true
    end

    def finish
      return unless @active

      check_owner
      Coverage.suspend unless @restart
      @raw = Coverage.result(stop: @restart, clear: true)
      @active = false
      @loaded.merge(@raw.keys) if @restart
    end

    def observations
      raw = @raw || {}
      @raw = nil
      executed = {}
      raw.each do |path, stats|
        next unless yield(path)

        executed[path] = true if @restart || hit?(stats.fetch(@field))
      end
      [executed, @restart ? @loaded : raw.keys]
    end

    def relinquish
      @owned = false
    end

    private

    def hit?(lines)
      return !lines.empty? if @field == :oneshot_lines

      lines.any? { |hits| hits&.positive? }
    end

    def check_owner
      raise 'Coverage owner changed' unless @owned
    end

    def watch_ownership
      collector = self
      Coverage.singleton_class.prepend(Module.new do
        %i[start setup].each do |operation|
          define_method(operation) do |*args, **options|
            super(*args, **options).tap { collector.relinquish }
          end
        end
      end)
    end
  end

  module Adapter
    def peek
      {}
    end

    def peek_with_paths
      OneShot.collector.observations { |path| path.start_with?(@root_prefix) && !filtered?(path) }
    end
  end

  module Engine
    private

    def ensure_coverage_started; end
    def record_coverage_delta(*); end
  end

  module Reporting
    private

    def setup_coverage; end
    def emit_coverage_json; end
  end

  module EmptyBoot
    def initialize(**options)
      super(**options, peek: -> { [] })
    end
  end

  class << self
    attr_reader :collector

    def install(mode)
      @collector = Collector.new(mode)
      TestSift.singleton_class.prepend(Reporting)
      TestSift::Engine.prepend(Engine)
      TestSift::Tracker::CoverageAdapter.prepend(Adapter)
      TestSift::Tracker::LoadedFilesTracker.prepend(EmptyBoot) if mode == 'gitlab'
      RSpec.configure do |config|
        config.prepend_before(:example) { OneShot.collector.start }
        config.append_after(:example) { OneShot.collector.finish }
      end
    end
  end
end
