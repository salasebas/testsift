# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'open3'
require 'socket'
require 'yaml'

module OSSBenchmark
  TRACERS = {
    'testsift' => { gem: 'testsift', config: '.testsift', constant: 'TestSift',
                    outputs: %w[testsift_cache testsift_report testsift_coverage] },
    'rspec-tracer' => { gem: 'rspec-tracer', config: '.rspec-tracer', constant: 'RSpecTracer',
                        outputs: %w[rspec_tracer_cache rspec_tracer_report rspec_tracer_coverage] }
  }.freeze
  RSPEC_TRACER_VERSION = '2.0.0.rc.1'
  RUBY_ROOTS = ['~/.local/share/rv/rubies/ruby-%s', '~/.rubies/ruby-%s', '/opt/rubies/ruby-%s',
                '~/.rbenv/versions/%s', '~/.asdf/installs/ruby/%s', '~/.local/share/mise/installs/ruby/%s'].freeze
  HOST_ENV = %w[HOME PATH USER LOGNAME TMPDIR LANG LC_ALL LC_CTYPE TERM SHELL
                SSL_CERT_FILE SSL_CERT_DIR PKG_CONFIG_PATH SDKROOT DEVELOPER_DIR
                XDG_CACHE_HOME COREPACK_HOME PNPM_HOME].freeze
  PROXY_ENV = %w[HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy].freeze

  class SetupError < StandardError; end

  def self.local_docker_host
    output, status = Open3.capture2e('docker', 'context', 'inspect', '--format', '{{.Endpoints.docker.Host}}')
    return unless status.success? && output.start_with?('unix:///')

    "unix://#{File.realpath(output.strip.delete_prefix('unix://'))}"
  rescue SystemCallError
    nil
  end

  class Workspace
    SERVICES = File.join(__dir__, 'services.yml')
    SERVICE_LOCK = '/tmp/testsift-oss.lock'

    attr_reader :name, :spec, :path, :ruby_bin, :log

    def initialize(spec, runner:, workdir:, gem_source:, log:)
      @name = spec.fetch('name')
      @runner = runner
      @workers = runner.fetch('workers')
      @spec = spec
      @path = File.join(workdir, 'projects', @name)
      @bundle_path = File.join(workdir, 'bundle', "#{@name}-ruby-#{spec.fetch('ruby')}")
      @gem_source = gem_source
      @log = log
      @ruby_bin = find_ruby(spec.fetch('ruby'))
      @originals = {}
    end

    def env(extra = {})
      base = ENV.slice(*HOST_ENV)
      base.merge('PATH' => "#{@ruby_bin}:#{ENV.fetch('PATH')}", 'BUNDLE_GEMFILE' => gemfile,
                 'BUNDLE_PATH' => @bundle_path, 'BUNDLE_USER_CONFIG' => File::NULL).merge(project_env).merge(extra).compact
    end

    def sample_env(directory, extra)
      home = File.join(directory, 'home')
      FileUtils.mkdir_p(home)
      env(extra.merge('HOME' => home))
    end

    def project_env
      spec.fetch('env').transform_values { |value| value == '{workers}' ? @workers.to_s : value }
    end

    def gemfile
      File.join(@path, 'Gemfile.benchmark')
    end

    def run(*args, env: {}, chdir: @path)
      env = ENV.slice(*PROXY_ENV).merge(env)
      env = ENV.slice('DOCKER_CONFIG').merge(env, 'DOCKER_HOST' => @docker_host) if args.first == 'docker'
      output, status = Open3.capture2e(self.env(env), *args, chdir: chdir, unsetenv_others: true)
      File.open(@log, 'a') { |file| file.puts("$ #{args.join(' ')}\n#{output}") }
      return output if status.success?

      raise SetupError, "#{name}: #{args.join(' ')} failed (#{status.exitstatus}):\n#{output[-4000..] || output}"
    end

    def git(*args)
      run('git', '-C', @path, *args)
    end

    def check_tools
      missing = (spec.fetch('requires') + @runner.fetch('requires', [])).reject { |tool| executable?(tool) }
      raise SetupError, "#{name}: install or put on PATH: #{missing.join(', ')}" unless missing.empty?
    end

    def prepare(lockfile_replay:, docker_host:)
      check_tools
      lock_services(docker_host) unless spec.fetch('services').empty?
      verify_ports
      timings = {}
      timings[:checkout] = timed { checkout }
      timings[:gems] = timed { install_gems(lockfile_replay) }
      timings[:services] = timed { start_services }
      (spec.fetch('setup') + @runner.fetch('setup', [])).each_with_index do |step, index|
        next if step['creates'] && File.exist?(File.join(@path, step.fetch('creates')))

        verify_ports
        timings[:"setup_#{index}"] = timed { run(*step.fetch('run')) }
      end
      remember
      verify_clean
      timings
    end

    def verify_ports
      service_ports.each { |port| check_port(port, ipv4: !@started_services) }
      base = @runner['redis_port_base']
      return unless base

      1.upto(@workers) { |worker| check_port(base + worker) }
    end

    def service_ports
      @service_ports ||= spec.fetch('services').flat_map do |service|
        YAML.safe_load_file(SERVICES).fetch('services').fetch(service).fetch('ports').map do |mapping|
          Integer(mapping.split(':').fetch(1))
        end
      end
    end

    def check_port(port, ipv4: true)
      %w[127.0.0.1 0.0.0.0].each { |host| check_bind(host, port) } if ipv4
      %w[::1 ::].each { |host| check_ipv6(host, port) }
    rescue SystemCallError => e
      raise SetupError, "#{name}: port #{port} unavailable: #{e.message}"
    end

    def check_ipv6(host, port)
      check_bind(host, port)
    rescue Errno::EAFNOSUPPORT, Errno::EPROTONOSUPPORT, Errno::EADDRNOTAVAIL
      nil
    end

    def check_bind(host, port)
      address = Addrinfo.tcp(host, port)
      Socket.open(address.afamily, :STREAM) do |socket|
        socket.setsockopt(:IPV6, :V6ONLY, 1) if address.ipv6?
        socket.setsockopt(:SOCKET, :REUSEADDR, 1)
        socket.bind(address)
      end
    end

    def checkout
      validate_path
      clone
      ([spec.fetch('commit')] + spec.fetch('changes').map { |change| change.fetch('commit') }).each { fetch(_1) }
      verify_tag
      git('-c', 'advice.detachedHead=false', 'checkout', '--detach', spec.fetch('commit'))
      write_excludes
      write_tracer_configs
    end

    def clone
      marker = File.join(@path, '.git', 'testsift-oss')
      if File.exist?(@path)
        unless File.file?(marker) && File.read(marker) == spec.fetch('repository')
          raise SetupError, "refusing to reuse #{@path}, choose a fresh --workdir"
        end

        return verify_clean
      end

      FileUtils.mkdir_p(File.dirname(@path))
      run('git', 'clone', '--filter=blob:none', '--no-checkout', spec.fetch('repository'), @path,
          chdir: File.dirname(@path))
      File.write(marker, spec.fetch('repository'))
    end

    def verify_tag
      tagged = git('rev-parse', "#{spec.fetch('tag')}^{commit}").strip
      return if tagged == spec.fetch('commit')

      raise SetupError, "#{name}: tag #{spec['tag']} is #{tagged}, not #{spec['commit']}"
    end

    def fetch(commit)
      git('cat-file', '-e', "#{commit}^{commit}")
    rescue SetupError
      git('fetch', '--filter=blob:none', 'origin', commit)
    end

    def validate_path
      hidden = @path.split('/').grep(/\A\.[^.]/)
      return if hidden.empty?

      raise SetupError, "workspace path #{@path} has hidden components (#{hidden.join(', ')}); " \
                        'RuboCop and other projects skip hidden directories in glob specs'
    end

    def write_excludes
      exclude = File.join(@path, '.git', 'info', 'exclude')
      outputs = TRACERS.values.flat_map { |tracer| tracer.fetch(:outputs).map { |dir| "/#{dir}/" } }
      entries = %w[/Gemfile.benchmark /Gemfile.benchmark.lock] +
        TRACERS.values.map { |tracer| "/#{tracer.fetch(:config)}" } + outputs
      current = File.exist?(exclude) ? File.read(exclude) : ''
      missing = entries.reject { |entry| current.lines.map(&:strip).include?(entry) }
      File.write(exclude, current + missing.map { "#{_1}\n" }.join) unless missing.empty?
    end

    def write_tracer_configs
      body = spec.fetch('tracer_config').map { "  #{_1}\n" }.join
      TRACERS.each_value do |tracer|
        File.write(File.join(@path, tracer.fetch(:config)),
                   "#{tracer.fetch(:constant)}.configure do\n#{body}end\n")
      end
    end

    def install_gems(lockfile_replay)
      if spec['lockfile']
        lock = File.join(@path, 'Gemfile.lock')
        git('check-ignore', '-q', 'Gemfile.lock')
        FileUtils.cp(File.join(__dir__, spec.fetch('lockfile')), lock)
      end
      File.write(gemfile, <<~RUBY)
        eval_gemfile File.expand_path('Gemfile', __dir__)
        #{@gem_source}
        gem 'rspec-tracer', '= #{RSPEC_TRACER_VERSION}', require: false
      RUBY
      benchmark_lock = "#{gemfile}.lock"
      if lockfile_replay
        File.write(benchmark_lock, lockfile_replay)
      else
        FileUtils.cp(File.join(@path, 'Gemfile.lock'), benchmark_lock)
      end
      run('bundle', 'install', '--jobs', '8', env: { 'BUNDLE_FROZEN' => (!lockfile_replay.nil?).to_s })
      run('bundle', 'check')
      verify_conservative_lock(benchmark_lock)
      return unless lockfile_replay && File.read(benchmark_lock) != lockfile_replay

      raise SetupError, "#{name}: Bundler changed the replayed lockfile"
    end

    def verify_conservative_lock(benchmark_lock)
      pattern = /^    (\S+) \((\S+)\)$/
      project = File.read(File.join(@path, 'Gemfile.lock')).scan(pattern)
      changed = project - File.read(benchmark_lock).scan(pattern)
      return if changed.empty?

      raise SetupError, "#{name}: adding the tracers changed locked gems: #{changed.first(10).inspect}"
    end

    def lock_services(docker_host)
      raise SetupError, "#{name}: database services require local Docker" unless docker_host

      @docker_host = docker_host
      flags = File::RDONLY | File::CREAT | File::NOFOLLOW | File::NONBLOCK
      @service_lock = File.open(SERVICE_LOCK, flags, 0o644)
      return if @service_lock.stat.file? && @service_lock.flock(File::LOCK_EX | File::LOCK_NB)

      raise SetupError, "#{name}: benchmark services already in use"
    rescue SystemCallError => e
      raise SetupError, "#{name}: cannot lock benchmark services: #{e.message}"
    end

    def start_services
      services = spec.fetch('services')
      return if services.empty?
      raise SetupError, "#{name}: benchmark services already in use" unless compose('ps', '-q', *services).strip.empty?

      verify_ports
      @started_services = true
      compose('up', '-d', '--wait', *services)
    end

    def stop_services
      compose('stop', *spec.fetch('services')) if @started_services
    ensure
      @started_services = false
      @service_lock&.close
    end

    def compose(*args)
      run('docker', 'compose', '-f', SERVICES, '-p', 'testsift-oss', *args, chdir: __dir__)
    end

    def service_images
      spec.fetch('services').to_h do |service|
        container = compose('ps', '-q', service).strip
        [service, run('docker', 'inspect', '--format', '{{.Config.Image}} {{.Image}}', container, chdir: __dir__).strip]
      end
    end

    def remember
      TRACERS.each_value { |tracer| snapshot(tracer.fetch(:config)) }
      snapshot(spec.dig('fault', 'path')) if spec['fault']
    end

    def snapshot(relative)
      return if @originals.key?(relative)

      full = File.join(@path, relative)
      @originals[relative] = File.exist?(full) ? [File.binread(full), File.mtime(full)] : nil
    end

    def reset
      @originals.each do |relative, original|
        full = File.join(@path, relative)
        if original
          FileUtils.mkdir_p(File.dirname(full))
          File.binwrite(full, original[0])
          File.utime(original[1], original[1], full)
        else
          FileUtils.rm_rf(full)
        end
      end
      clear_outputs
      spec.fetch('reset').each { |step| run(*step) }
      verify_clean
    end

    def clear_outputs
      TRACERS.each_value { |tracer| tracer.fetch(:outputs).each { |dir| FileUtils.rm_rf(File.join(@path, dir)) } }
    end

    def verify_clean
      status = git('status', '--porcelain', '--untracked-files=all')
      raise SetupError, "#{name}: workspace differs from the pin:\n#{status}" unless status.empty?
    end

    def apply_patch(patch, paths)
      paths.each { |relative| snapshot(relative) }
      run('git', 'apply', '--whitespace=nowarn', patch)
    end

    def patch_for(change)
      commit = change.fetch('commit')
      [git('diff', '--binary', "#{commit}^", commit),
       git('diff', '--name-only', '--no-renames', "#{commit}^", commit).lines.map(&:strip)]
    end

    def replace(relative, from, to)
      full = File.join(@path, relative)
      text = File.binread(full)
      unless text.scan(from).size == 1
        raise SetupError,
              "#{name}: #{relative} does not contain #{from.inspect} exactly once"
      end

      File.binwrite(full, text.sub(from, to))
    end

    def append(relative, text)
      File.open(File.join(@path, relative), 'a') { |file| file.write(text) }
    end

    def ruby_description
      run('ruby', '-v').strip
    end

    def tool_versions
      spec.fetch('versions').to_h { |probe| [probe.join(' '), run(*probe).lines.first.to_s.strip] }
    end

    private

    def timed
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    def executable?(tool)
      env.fetch('PATH').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, tool)) }
    end

    def find_ruby(version)
      return File.dirname(RbConfig.ruby) if RUBY_ENGINE == 'ruby' && version == RUBY_VERSION

      RUBY_ROOTS.each do |root|
        bin = File.join(File.expand_path(format(root, version)), 'bin')
        next unless File.executable?(File.join(bin, 'ruby'))

        actual, = Open3.capture2(File.join(bin, 'ruby'), '-e', 'print RUBY_VERSION')
        return bin if actual == version
      end
      raise SetupError, "#{name}: Ruby #{version} not found under #{RUBY_ROOTS.join(', ')}"
    end
  end
end
