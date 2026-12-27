# frozen_string_literal: true

require 'json'
require 'coverage'

module OneShot
  module SnapshotTiming
    def peek_result
      OneShot.measure(:peek) { super }
    end

    def result(...)
      OneShot.measure(:result) { super }
    end
  end

  @metrics = Hash.new { |hash, key| hash[key] = { calls: 0, seconds: 0.0 } }

  def self.measure(key)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
  ensure
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    @metrics[key][:calls] += 1
    @metrics[key][:seconds] += elapsed
  end

  def self.finish
    File.write(ENV.fetch('METRICS'), JSON.generate(@metrics))
  end
end

at_exit { OneShot.finish }
Coverage.singleton_class.prepend(OneShot::SnapshotTiming) if ENV['PROFILE']
mode = ENV.fetch('COLLECTOR')
case mode
when 'crystalball', 'crystalball-oneshot', 'crystalball-oneshot-only'
  require 'crystalball'
  if ENV['CRYSTALBALL'] == 'true'
    Crystalball::MapGenerator.start! do |config|
      config.map_storage_path = ENV.fetch('CRYSTALBALL_EXECUTION_MAP_PATH')
      strategy = if mode == 'crystalball'
                   Crystalball::MapGenerator::CoverageStrategy
                 else
                   Crystalball::MapGenerator::OneshotCoverageStrategy
                 end
      config.register strategy.new
      config.register Crystalball::MapGenerator::DescribedClassStrategy.new unless mode == 'crystalball-oneshot-only'
    end
  end
  return
when 'lines', 'branches'
  Coverage.start(lines: true, branches: mode == 'branches')
  require 'testsift'
  if mode == 'branches'
    at_exit do
      report = Coverage.peek_result.select { |path, _| path.start_with?("#{Dir.pwd}/") }
      raise 'missing branches' unless report.values.any? { |stats| stats.fetch(:branches).any? }

      File.write("#{ENV.fetch('METRICS')}.branches", JSON.generate(report))
    end
  end
when 'gitlab', 'resident', 'counters'
  require 'testsift'
  require_relative 'collector'
  OneShot.install(mode)
else
  raise "unknown collector #{mode}"
end

TestSift.start unless ENV['RAILS_ENV'] == 'test'
