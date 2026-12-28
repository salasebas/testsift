# frozen_string_literal: true

require 'tmpdir'
require 'yaml'

require_relative 'checkout'

module DefinitionMap
  CORPUS = YAML.safe_load_file(File.join(ROOT, 'benchmark/oss/corpus.yml')).fetch('projects')

  class Project
    attr_reader :name, :checkout, :workspace, :spec

    def initialize(name, workdir:, output:, seed:, eager:)
      @name = name
      @spec = CORPUS.fetch(name).merge('name' => name)
      @runner = @spec.dig('runners', 'rspec').merge('name' => 'rspec')
      @workdir = workdir
      @workspace = OSSBenchmark::Workspace.new(
        @spec, runner: @runner, workdir: workdir, log: File.join(output, 'setup.log'),
               gem_source: "gem 'testsift', path: #{ROOT.inspect}, require: false"
      )
      command = @runner.fetch('command').map { _1.sub('{seed}', seed.to_s) } + @spec.dig('suites', 'definitions')
      env = @workspace.env(eager ? { 'CI' => '1' } : {})
      @checkout = Checkout.new(@workspace.path, env: env, command: command)
    end

    def prepare
      @workspace.prepare(lockfile_replay: nil, docker_host: OSSBenchmark.local_docker_host).tap { @prepared = true }
    end

    # Resetting deletes tracer output and flushes Redis, so it needs a workspace that prepare accepted.
    def stop
      FileUtils.rm_rf(@workers) if @workers
      @workspace.reset if @prepared
    ensure
      @workspace.stop_services
    end

    def workers(count)
      @workers = Dir.mktmpdir("#{name}-workers-", @workdir)
      (1..count).each { |number| prepare_worker(number) }
      threads = (1..count).map do |number|
        Thread.new { @checkout.clone(File.join(@workers, number.to_s), worker_env(number)) }
      end
      threads.map(&:value)
    ensure
      threads&.each(&:kill)&.each(&:join)
    end

    private

    def worker_env(number)
      case name
      when 'mastodon' then { 'TEST_ENV_NUMBER' => number.to_s }
      when 'discourse' then { 'TEST_ENV_NUMBER' => number.to_s,
                              'DISCOURSE_MESSAGE_BUS_REDIS_PORT' => redis_port(number).to_s }
      else {}
      end
    end

    # Discourse starts its own Redis on this port and flushes whatever answers there.
    def redis_port(number) = 10_000 + number

    def prepare_worker(number)
      if name == 'discourse'
        unless system('which', 'redis-server', out: File::NULL)
          raise OSSBenchmark::SetupError, 'discourse: install redis-server'
        end

        @workspace.check_port(redis_port(number))
      end
      create_database(number)
    end

    def create_database(number)
      source, target, user = case name
                             when 'mastodon' then ['mastodon_test', "mastodon_test#{number}", 'postgres']
                             when 'discourse' then ['discourse_test', "discourse_test_#{number}", 'discourse']
                             end
      return unless source

      ["DROP DATABASE IF EXISTS #{target}", "CREATE DATABASE #{target} TEMPLATE #{source}"].each do |sql|
        @workspace.compose('exec', '-T', "#{name}-postgres", 'psql', '-U', user, '-d', 'postgres', '-c', sql)
      end
    end
  end
end
