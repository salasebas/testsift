# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require_relative '../../benchmark/oss/run'

RSpec.describe OSSBenchmark do
  describe OSSBenchmark::ProjectRun do
    let(:spec) { YAML.safe_load_file(OSSBenchmark::MANIFEST).fetch('projects').fetch('rubocop') }
    let(:options) { { cases: %w[full warm changed fault], changes: %w[style_for comments_help] } }
    let(:runner) { instance_double(OSSBenchmark::Runner, options: options) }
    let(:workspace) { instance_double(OSSBenchmark::Workspace, spec: spec) }
    let(:cells) { described_class.new(runner, workspace, 'unused').cells(%w[testsift rspec-tracer]) }

    it 'schedules one measured RSpec control per source tree even without an explicit plain case' do
      controls = cells.filter_map { |kase, _, variant| variant || 'base' if kase == 'plain' }
      expect(controls).to contain_exactly('base', 'style_for', 'comments_help', 'fault')
    end

    it 'gives both tracers the same changes as RSpec' do
      variants = cells.select { |kase, _, _| kase == 'changed' }.map { |_, tracer, variant| [tracer, variant] }
      expect(variants).to match_array(%w[testsift rspec-tracer].product(%w[style_for comments_help]))
    end

    it 'matches coverage and the fault to separate controls' do
      options[:cases] = %w[coverage_control fault]
      expect(cells.select { |kase, _, _| kase == 'plain' }).to contain_exactly(['plain', nil, nil],
                                                                               ['plain', nil, 'fault'])
    end
  end

  describe OSSBenchmark::Runner do
    let(:spec) { YAML.safe_load_file(OSSBenchmark::MANIFEST).fetch('projects').fetch('discourse') }

    it 'counts only nonempty turbo groups plus multisite for fixed lists of spec files' do
      counts = %w[smoke subset full].map do |suite|
        described_class.new(output: 'tmp/unused-output', runner: 'turbo', suite: suite).expected_processes(spec)
      end
      expect(counts).to eq([3, 7, 9])
    end
  end

  describe OSSBenchmark::Workspace, if: RUBY_ENGINE == 'ruby' do
    let(:overrides) do
      %w[DATABASE_URL PRIMARY_DATABASE_URL REDIS_URL PGHOST PGPORT RAILS_DB http_proxy XDG_CONFIG_HOME]
    end
    let(:spec) do
      { 'name' => 'app', 'ruby' => RUBY_VERSION, 'env' => { 'PGHOST' => '127.0.0.1' }, 'requires' => [],
        'services' => [] }
    end
    let(:workspace) { described_class.new(spec, runner: { 'workers' => 1 }, workdir: 'tmp', gem_source: '', log: nil) }

    around do |example|
      previous = ENV.to_h
      overrides.each { |key| ENV[key] = 'external' }
      example.run
    ensure
      ENV.replace(previous)
    end

    it 'uses only the corpus database settings for setup and test commands' do
      expect(workspace.env.slice(*overrides)).to eq('PGHOST' => '127.0.0.1')
    end

    it 'isolates personal RSpec options and proxy settings during measurements' do
      Dir.mktmpdir do |dir|
        sample = workspace.sample_env(dir, {})
        actual = sample.values_at('HOME', 'XDG_CONFIG_HOME', 'http_proxy', 'BUNDLE_USER_CONFIG')
        expect(actual).to eq([File.join(dir, 'home'), nil, nil, File::NULL])
      end
    end

    def service_workspace(name, directory)
      project = YAML.safe_load_file(OSSBenchmark::MANIFEST).fetch('projects').fetch(name)
      project['name'] = name
      project['ruby'] = RUBY_VERSION
      project['requires'] = []
      described_class.new(project, runner: project.fetch('runners').fetch('rspec'), workdir: directory,
                                   gem_source: '', log: File.join(directory, 'setup.log'))
    end

    it 'checks the published ports used by each Rails test environment', :aggregate_failures do
      mastodon = service_workspace('mastodon', 'tmp')
      discourse = service_workspace('discourse', 'tmp')
      expect(mastodon.service_ports).to contain_exactly(Integer(mastodon.project_env.fetch('DB_PORT')), 6379)
      ports = discourse.project_env.fetch_values('PGPORT', 'DISCOURSE_REDIS_PORT')
      expect(discourse.service_ports).to match_array(ports.map(&:to_i))
    end

    context 'with local Docker' do
      let(:directory) { Dir.mktmpdir }
      let(:workspace) { service_workspace('mastodon', directory) }
      let(:calls) { [] }

      def endpoint
        'unix:///tmp/first.sock'
      end

      before do
        stub_const('OSSBenchmark::Workspace::SERVICE_LOCK', File.join(directory, 'services.lock'))
        allow(workspace).to receive(:service_ports).and_return([])
        allow(Open3).to receive(:capture2e) do |env, *args, **_options|
          calls << [args, env.slice('DOCKER_HOST', 'DOCKER_CONTEXT')]
          ['', instance_double(Process::Status, success?: true)]
        end
        workspace.lock_services(endpoint)
      end

      after do
        workspace.stop_services
        FileUtils.remove_entry(directory)
      end

      it 'rejects another checkout before it can start or stop services', :aggregate_failures do
        stub_const('OSSBenchmark::Workspace::SERVICES', File.join(directory, 'other.yml'))
        other = service_workspace('mastodon', File.join(directory, 'other'))
        expect { other.prepare(lockfile_replay: nil, docker_host: endpoint) }.to raise_error(/already in use/)
        other.stop_services
        expect(calls).to be_empty
      end

      it 'pins Compose, Redis resets and cleanup to the initial Docker socket' do
        workspace.start_services
        ENV.update('DOCKER_CONTEXT' => 'another-context', 'DOCKER_HOST' => 'unix:///tmp/second.sock')
        workspace.run(*workspace.spec.fetch('reset').first)
        workspace.stop_services
        expect(calls.map(&:last)).to eq(Array.new(4, { 'DOCKER_HOST' => endpoint }))
      end
    end

    def parallel_workspace(port)
      runner = { 'workers' => 1, 'redis_port_base' => port - 1 }
      described_class.new(spec, runner: runner, workdir: 'tmp', gem_source: '', log: nil)
    end

    def with_listener(host)
      address = Addrinfo.tcp(host, 0)
      Socket.open(address.afamily, :STREAM) do |socket|
        socket.setsockopt(:IPV6, :V6ONLY, 1) if address.ipv6?
        socket.bind(address)
        socket.listen(1)
        yield socket, socket.local_address.ip_port
      end
    rescue Errno::EAFNOSUPPORT, Errno::EPROTONOSUPPORT, Errno::EADDRNOTAVAIL
      raise unless address.ipv6?

      skip 'IPv6 unavailable'
    end

    def expect_busy_port(project, port)
      expect { project.prepare(lockfile_replay: nil, docker_host: nil) }
        .to raise_error(OSSBenchmark::SetupError, /port #{port}/)
    end

    %w[127.0.0.1 0.0.0.0 ::1 ::].each do |host|
      it "rejects occupied service and worker ports on #{host} before setup", :aggregate_failures do
        with_listener(host) do |socket, port|
          allow(workspace).to receive(:service_ports).and_return([port])
          [workspace, parallel_workspace(port)].each { |project| expect_busy_port(project, port) }
          expect(socket.accept_nonblock(exception: false)).to eq(:wait_readable)
        end
      end
    end
  end
end
