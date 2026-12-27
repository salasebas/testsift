# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'tmpdir'

require 'testsift/rspec/parallel_tests'

# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/VerifiedDoubles
# rubocop:disable RSpec/MultipleMemoizedHelpers, RSpec/StubbedMock, RSpec/MessageSpies
RSpec.describe TestSift::RSpec::ParallelTests do
  let(:tmp_base)    { Dir.mktmpdir }
  let(:lock_file)   { File.join(tmp_base, 'testsift.lock') }
  let(:cache_path)  { File.join(tmp_base, 'testsift_cache', 'parallel_tests_1') }
  let(:report_path) { File.join(tmp_base, 'testsift_report', 'parallel_tests_1') }
  let(:coverage_path) { File.join(tmp_base, 'testsift_coverage', 'parallel_tests_1') }
  let(:logger) { spy('Logger') }

  around do |example|
    original_env = ENV.to_hash.slice('TEST_ENV_NUMBER', 'PARALLEL_TEST_GROUPS', 'TESTSIFT_VERBOSE', 'PARALLEL_PID_FILE')
    %w[TEST_ENV_NUMBER PARALLEL_TEST_GROUPS TESTSIFT_VERBOSE PARALLEL_PID_FILE].each { |k| ENV.delete(k) }

    example.run
  ensure
    %w[TEST_ENV_NUMBER PARALLEL_TEST_GROUPS TESTSIFT_VERBOSE PARALLEL_PID_FILE].each { |k| ENV.delete(k) }
    original_env.each { |k, v| ENV[k] = v }
  end

  before do
    allow(TestSift).to receive_messages(lock_file: lock_file, cache_path: cache_path,
                                        report_path: report_path, coverage_path: coverage_path,
                                        logger: logger, simplecov?: false,
                                        cache_retention_local_count: nil,
                                        cache_size_warn_per_file_mb: nil,
                                        cache_size_warn_total_mb: nil)
    [cache_path, report_path, coverage_path].each { |p| FileUtils.mkdir_p(File.dirname(p)) }
  end

  after { FileUtils.rm_rf(tmp_base) if tmp_base }

  describe '.active?' do
    it 'returns false when neither env var is set' do
      expect(described_class.active?).to be(false)
    end

    it 'returns false when only TEST_ENV_NUMBER is set' do
      ENV['TEST_ENV_NUMBER'] = '1'
      expect(described_class.active?).to be(false)
    end

    it 'returns false when only PARALLEL_TEST_GROUPS is set' do
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.active?).to be(false)
    end

    it 'returns true when both env vars are set' do
      ENV['TEST_ENV_NUMBER'] = '1'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.active?).to be(true)
    end
  end

  it 'warns only once and leaves tracing disabled on repeated starts without a group count' do
    ENV['TEST_ENV_NUMBER'] = '2'
    worker = TestSift.clone
    worker.instance_variable_set(:@started, false)
    worker.instance_variable_set(:@engine, nil)

    2.times { worker.start }

    expect(worker.engine).to be_nil
    expect(logger).to have_received(:warn).with(/TEST_ENV_NUMBER.*PARALLEL_TEST_GROUPS/).once
  end

  describe '.narrator?' do
    it 'is true when parallel_tests is not active (single process is its own narrator)' do
      expect(described_class.narrator?).to be(true)
    end

    it 'is true when TEST_ENV_NUMBER is empty string under parallel_tests' do
      ENV['TEST_ENV_NUMBER'] = ''
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.narrator?).to be(true)
    end

    it 'is true for the first worker (TEST_ENV_NUMBER == 1)' do
      ENV['TEST_ENV_NUMBER'] = '1'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.narrator?).to be(true)
    end

    it 'is false for non-first workers' do
      ENV['TEST_ENV_NUMBER'] = '2'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.narrator?).to be(false)
    end
  end

  describe '.verbose?' do
    it 'is false by default' do
      expect(described_class.verbose?).to be(false)
    end

    it 'is true when TESTSIFT_VERBOSE=true' do
      ENV['TESTSIFT_VERBOSE'] = 'true'
      expect(described_class.verbose?).to be(true)
    end
  end

  describe '.log_rollups?' do
    it 'is true when narrator? is true' do
      ENV['TEST_ENV_NUMBER'] = '1'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.log_rollups?).to be(true)
    end

    it 'is false for a non-narrator worker without verbose' do
      ENV['TEST_ENV_NUMBER'] = '2'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      expect(described_class.log_rollups?).to be(false)
    end

    it 'is true for a non-narrator worker when verbose is on' do
      ENV['TEST_ENV_NUMBER'] = '2'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      ENV['TESTSIFT_VERBOSE'] = 'true'
      expect(described_class.log_rollups?).to be(true)
    end
  end

  describe '.setup!' do
    before do
      ENV['TEST_ENV_NUMBER'] = '3'
      ENV['PARALLEL_TEST_GROUPS'] = '4'
      stub_const('ParallelTests', Module.new)
    end

    it 'returns false when parallel_tests is inactive' do
      ENV.delete('TEST_ENV_NUMBER')
      ENV.delete('PARALLEL_TEST_GROUPS')
      expect(described_class.setup!).to be(false)
    end

    it 'writes the TEST_ENV_NUMBER into the lock file and returns true' do
      expect(described_class.setup!).to be(true)
      expect(File.read(lock_file).to_i).to eq(3)
    end

    it 'keeps the max across concurrent writers (a prior higher value is preserved)' do
      File.write(lock_file, "7\n")

      described_class.setup!

      expect(File.read(lock_file).to_i).to eq(7)
    end

    it 'replaces a lower prior value with the current TEST_ENV_NUMBER' do
      File.write(lock_file, "1\n")

      described_class.setup!

      expect(File.read(lock_file).to_i).to eq(3)
    end

    it 'can start with a manually configured group and no parent PID file' do
      ENV['PARALLEL_TEST_GROUPS'] = '1'
      expect(described_class.setup!).to be(true)
    end

    it 'returns false + logs an error when parallel_tests gem is missing' do
      hide_const('ParallelTests')
      allow(described_class).to receive(:require).with('parallel_tests').and_raise(LoadError, 'no gem')

      expect(described_class.setup!).to be(false)
      expect(logger).to have_received(:error).with(/Failed to load parallel_tests/)
    end

    it 'drops a .testsift_boot breadcrumb in this worker\'s cache dir' do
      described_class.setup!

      boot_path = File.join(cache_path, described_class::BOOT_MARKER_FILENAME)
      expect(File).to exist(boot_path)
      payload = JSON.parse(File.read(boot_path))
      expect(payload).to include('pid' => Process.pid, 'test_env_number' => '3')
      expect(payload['started_at']).to match(/\A\d{4}-\d{2}-\d{2}T/)
    end

    it 'logs and continues when the boot-marker write raises (graceful degradation)' do
      allow(File).to receive(:write).and_raise(StandardError, 'disk full')

      expect(described_class.setup!).to be(true)
      expect(logger).to have_received(:warn).with(/failed to write boot marker/)
    end
  end

  describe '.touch_done!' do
    it 'writes the .testsift_done marker into the worker cache dir' do
      described_class.touch_done!

      done_path = File.join(cache_path, described_class::DONE_MARKER_FILENAME)
      expect(File).to exist(done_path)
      expect(File.read(done_path)).to match(/\A\d{4}-\d{2}-\d{2}T/)
    end

    it 'creates the cache dir when it does not yet exist (no-examples / early-exit path)' do
      FileUtils.rm_rf(File.dirname(cache_path))

      described_class.touch_done!

      expect(File.directory?(cache_path)).to be(true)
    end

    it 'logs and returns nil on StandardError — never propagates exit status' do
      allow(File).to receive(:write).and_raise(StandardError, 'disk full')

      expect { described_class.touch_done! }.not_to raise_error
      expect(logger).to have_received(:warn).with(/failed to write done marker/)
    end
  end

  describe '.wait_for_peer_done_markers!' do
    let(:base_dir) { File.dirname(cache_path) }

    def write_marker(worker, name)
      dir = File.join(base_dir, "parallel_tests_#{worker}")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, name), 'x')
    end

    it 'returns immediately when every booted peer has a .done marker' do
      write_marker(1, described_class::BOOT_MARKER_FILENAME)
      write_marker(1, described_class::DONE_MARKER_FILENAME)
      write_marker(2, described_class::BOOT_MARKER_FILENAME)
      write_marker(2, described_class::DONE_MARKER_FILENAME)
      expect(described_class).not_to receive(:sleep)

      expect { described_class.wait_for_peer_done_markers! }.not_to raise_error
      expect(logger).not_to have_received(:warn)
    end

    it 'returns immediately when no peer ever wrote .boot (single-process / inactive)' do
      expect(described_class).not_to receive(:sleep)
      expect { described_class.wait_for_peer_done_markers! }.not_to raise_error
    end

    it 'logs the missing-peer warning and proceeds once the deadline elapses' do
      write_marker(2, described_class::BOOT_MARKER_FILENAME)
      stub_const("#{described_class}::PEER_DONE_DEADLINE_SECONDS", 0)
      expect(described_class).not_to receive(:sleep)

      expect { described_class.wait_for_peer_done_markers! }.not_to raise_error
      expect(logger).to have_received(:warn)
        .with(/peers booted without finishing within 0s.*parallel_tests_2/)
    end

    it 'returns once a previously-missing .done marker appears mid-poll' do
      write_marker(2, described_class::BOOT_MARKER_FILENAME)
      expect(described_class).to receive(:sleep).once do
        write_marker(2, described_class::DONE_MARKER_FILENAME)
      end

      expect { described_class.wait_for_peer_done_markers! }.not_to raise_error
      expect(logger).not_to have_received(:warn)
    end
  end

  describe '.last_process?' do
    before { ENV['PARALLEL_TEST_GROUPS'] = '4' }

    it 'is false when parallel_tests is inactive' do
      ENV.delete('PARALLEL_TEST_GROUPS')
      expect(described_class.last_process?).to be(false)
    end

    it 'is false when the parallel_tests gem is not loaded' do
      ENV['TEST_ENV_NUMBER'] = ''
      hide_const('ParallelTests')

      expect(described_class.last_process?).to be(false)
    end

    it 'is true for the first worker (TEST_ENV_NUMBER empty)' do
      ENV['TEST_ENV_NUMBER'] = ''
      require 'parallel_tests'

      expect(described_class.last_process?).to be(true)
    end

    it 'is true for the first worker (TEST_ENV_NUMBER == "1")' do
      ENV['TEST_ENV_NUMBER'] = '1'
      require 'parallel_tests'

      expect(described_class.last_process?).to be(true)
    end

    it 'is false for a non-first worker in a regular parallel run' do
      ENV['TEST_ENV_NUMBER'] = '2'
      require 'parallel_tests'

      expect(described_class.last_process?).to be(false)
    end
  end

  describe '.remove_lock_file!' do
    it 'removes the lock file if present' do
      File.write(lock_file, '1')
      described_class.remove_lock_file!
      expect(File.exist?(lock_file)).to be(false)
    end

    it 'is a no-op when the lock file is already gone' do
      expect { described_class.remove_lock_file! }.not_to raise_error
    end
  end

  describe '.peer_paths_for' do
    it 'returns the existing parallel_tests_* subdirs in the base dir' do
      ENV['PARALLEL_TEST_GROUPS'] = '3'
      base = File.join(tmp_base, 'peers')
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_3'))

      expect(described_class.peer_paths_for(base)).to contain_exactly(
        File.join(base, 'parallel_tests_1'),
        File.join(base, 'parallel_tests_3')
      )
    end

    # Regression: parallel_tests sets PARALLEL_TEST_GROUPS to the
    # user-requested num_processes (CPU count by default), not the
    # actual worker count. When num_processes < spawned-worker count,
    # iterating `1..ENV['PARALLEL_TEST_GROUPS']` would skip the trailing
    # peer dirs and silently lose their snapshots in the merge.
    it 'finds peer dirs whose index exceeds PARALLEL_TEST_GROUPS' do
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      base = File.join(tmp_base, 'peers')
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_2'))
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_4'))

      expect(described_class.peer_paths_for(base)).to contain_exactly(
        File.join(base, 'parallel_tests_1'),
        File.join(base, 'parallel_tests_2'),
        File.join(base, 'parallel_tests_4')
      )
    end

    it 'finds peer dirs even when PARALLEL_TEST_GROUPS is unset' do
      base = File.join(tmp_base, 'peers')
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))

      expect(described_class.peer_paths_for(base)).to contain_exactly(
        File.join(base, 'parallel_tests_1')
      )
    end

    it 'returns an empty array when no parallel_tests_* dirs exist' do
      ENV['PARALLEL_TEST_GROUPS'] = '4'
      base = File.join(tmp_base, 'peers')
      FileUtils.mkdir_p(base)

      expect(described_class.peer_paths_for(base)).to eq([])
    end

    it 'rejects file entries with parallel_tests_ prefix' do
      base = File.join(tmp_base, 'peers')
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))
      File.write(File.join(base, 'parallel_tests_2.json'), 'not a dir')

      expect(described_class.peer_paths_for(base)).to contain_exactly(
        File.join(base, 'parallel_tests_1')
      )
    end
  end

  describe '.peer_example_ids' do
    let(:other) { File.join(File.dirname(cache_path), 'parallel_tests_2') }

    before do
      ENV['PARALLEL_PID_FILE'] = 'current'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      FileUtils.mkdir_p([cache_path, other])
    end

    it 'forgoes skips when --only-group reports one process even for multiple groups' do
      ENV['PARALLEL_TEST_GROUPS'] = '1'
      expect(described_class).not_to receive(:sleep)
      expect(described_class.peer_example_ids(['a'], wait: true)).to be_nil
    end

    it 'announces cold workers and returns only the identities discovered by other workers on a warm run' do
      expect(described_class).not_to receive(:sleep)
      allow(TestSift).to receive(:cache_path).and_return(other)
      described_class.peer_example_ids(%w[b shared], wait: false)
      allow(TestSift).to receive(:cache_path).and_return(cache_path)

      expect(described_class.peer_example_ids(%w[a shared], wait: true)).to eq(Set['b', 'shared'])
    end

    it 'waits for a late peer even when its selection is empty' do
      expect(described_class).to receive(:sleep).with(0.01).once do
        allow(TestSift).to receive(:cache_path).and_return(other)
        described_class.peer_example_ids([], wait: false)
        allow(TestSift).to receive(:cache_path).and_return(cache_path)
      end

      expect(described_class.peer_example_ids(['a'], wait: true)).to be_empty
    end

    it 'rejects a stale worker list and abandons skips at the deadline' do
      expect(described_class).not_to receive(:sleep)
      allow(TestSift).to receive(:cache_path).and_return(other)
      described_class.peer_example_ids(['old'], wait: false)
      ENV['PARALLEL_PID_FILE'] = 'new'
      allow(TestSift).to receive(:cache_path).and_return(cache_path)
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(0, 2)

      expect(described_class.peer_example_ids(['a'], wait: true)).to be_nil
      expect(logger).to have_received(:warn).with(/missing worker identities/)
    end

    it 'abandons skips if the worker cannot publish its identities' do
      allow(File).to receive(:rename).and_raise(Errno::EACCES)
      expect(described_class.peer_example_ids(['a'], wait: true)).to be_nil
      expect(logger).to have_received(:warn).with(/Running all selected examples/)
    end
  end

  describe '.finalize!' do
    before do
      ENV['TEST_ENV_NUMBER'] = ''
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      File.write(lock_file, "2\n")
      require 'parallel_tests'
      allow(ParallelTests).to receive(:wait_for_other_processes_to_finish)
      allow(described_class).to receive(:wait_for_peer_done_markers!)
      allow(described_class).to receive(:merge_snapshot!).and_return(:merged)
      allow(described_class).to receive(:merge_coverage!)
      allow(described_class).to receive(:emit_merged_reporters!)
      allow(described_class).to receive(:purge_worker_dirs!)
    end

    it 'is a no-op when parallel_tests is inactive' do
      ENV.delete('TEST_ENV_NUMBER')
      ENV.delete('PARALLEL_TEST_GROUPS')
      expect(described_class.finalize!).to be(false)
    end

    context 'with selected groups' do
      let(:pids) { double(all: [31, 32]) }

      before do
        ENV['PARALLEL_TEST_GROUPS'] = '1'
        ENV['PARALLEL_PID_FILE'] = 'selected'
        ENV['TEST_ENV_NUMBER'] = '3'
        allow(ParallelTests).to receive(:pids).and_return(pids)
        allow(Process).to receive(:pid).and_return(31)
        described_class.setup!
      end

      it 'merges only when all registered groups finish, even if the launcher list is empty' do
        expect(described_class).not_to receive(:sleep)
        ENV['TEST_ENV_NUMBER'] = '2'
        allow(Process).to receive(:pid).and_return(32)
        described_class.setup!
        allow(pids).to receive(:all).and_return([])
        expect(described_class.finalize!).to be(false)
        expect(described_class).not_to have_received(:merge_snapshot!)

        allow(Process).to receive(:pid).and_return(31)
        allow(pids).to receive(:all).and_return([31, 32])
        expect(described_class.finalize!).to be(true)
        expect(described_class).to have_received(:merge_snapshot!).once
        expect(ParallelTests).not_to have_received(:wait_for_other_processes_to_finish)
        expect(File).not_to exist(lock_file)
      end

      it 'retries inconsistent launcher reads and waits for a late registration' do
        allow(pids).to receive(:all).and_return([], [31, 32], [31, 32])
        calls = 0
        expect(described_class).to receive(:sleep).with(0.01).twice do
          calls += 1
          next unless calls == 2

          allow(Process).to receive(:pid).and_return(32)
          described_class.setup!
          allow(Process).to receive(:pid).and_return(31)
        end

        expect(described_class.finalize!).to be(false)
        expect(described_class).not_to have_received(:merge_snapshot!)
      end

      it 'bounds the wait for a process that did not start TestSift' do
        expect(described_class).to receive(:sleep).with(0.01).once
        allow(Process).to receive(:clock_gettime).and_call_original
        allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(0, 0, 2)
        allow(pids).to receive(:all).and_raise(JSON::ParserError)
        expect(described_class.finalize!).to be(true)
        expect(described_class).to have_received(:merge_snapshot!).once
        expect(described_class).not_to have_received(:purge_worker_dirs!)
        expect(File).to exist(lock_file)

        allow(Process).to receive(:pid).and_return(32)
        allow(pids).to receive(:all).and_return([32])
        described_class.setup!
        expect(described_class.finalize!).to be(true)
        expect(described_class).to have_received(:merge_snapshot!).twice
        expect(described_class).to have_received(:purge_worker_dirs!).once
        expect(File).not_to exist(lock_file)
      end

      it 'ignores participants from an earlier invocation' do
        expect(described_class).not_to receive(:sleep)
        ENV['PARALLEL_PID_FILE'] = 'current'
        allow(Process).to receive(:pid).and_return(32)
        allow(pids).to receive(:all).and_return([32])
        described_class.setup!
        expect(described_class.finalize!).to be(true)
        expect(described_class).to have_received(:merge_snapshot!).once
      end
    end

    it 'is a no-op when this process is not the first worker' do
      ENV['TEST_ENV_NUMBER'] = '2'
      expect(described_class.finalize!).to be(false)
      expect(described_class).not_to have_received(:merge_snapshot!)
    end

    # Every worker — elected or not — drops a .done marker as the
    # first thing in finalize. The elected worker's
    # wait_for_peer_done_markers! reads exactly these markers; if
    # touch_done! were gated on last_process?, non-elected workers
    # would never signal completion and the elected would always
    # time out.
    it 'writes the .done marker even on non-elected workers' do
      ENV['TEST_ENV_NUMBER'] = '2'
      described_class.finalize!

      # `TestSift.cache_path` is stubbed to a fixed path in this
      # spec (parallel_tests_1 in the helper); the non-elected
      # branch still routes through that stub, so .done lands there.
      expect(File).to exist(File.join(cache_path, described_class::DONE_MARKER_FILENAME))
    end

    it 'does not replay reports or warnings when no worker saved a snapshot' do
      allow(described_class).to receive(:merge_snapshot!).and_return(nil)
      described_class.finalize!
      expect(described_class).not_to have_received(:emit_merged_reporters!)
    end

    it 'runs the merge + cleanup sequence on the first (elected) worker' do
      result = described_class.finalize!

      expect(result).to be(true)
      expect(described_class).to have_received(:wait_for_peer_done_markers!)
      expect(described_class).to have_received(:merge_snapshot!)
      expect(described_class).to have_received(:merge_coverage!)
      expect(described_class).to have_received(:emit_merged_reporters!)
      expect(described_class).to have_received(:purge_worker_dirs!)
      expect(File.exist?(lock_file)).to be(false)
    end

    it 'skips coverage merge when SimpleCov owns coverage emission' do
      allow(TestSift).to receive(:simplecov?).and_return(true)

      described_class.finalize!

      expect(described_class).not_to have_received(:merge_coverage!)
    end

    # The peer-done barrier MUST run after the pid wait + before the
    # merge. The pid wait alone is the weak signal that motivated
    # this barrier; running merge before peer-done verification would
    # let a slow peer's snapshot land mid-merge and miss the union.
    it 'runs wait_for_peer_done_markers! between pid-wait and merge_snapshot!' do
      ordering = []
      allow(ParallelTests).to receive(:wait_for_other_processes_to_finish) { ordering << :pid_wait }
      allow(described_class).to receive(:wait_for_peer_done_markers!) { ordering << :peer_wait }
      allow(described_class).to receive(:merge_snapshot!) { ordering << :merge }

      described_class.finalize!

      expect(ordering).to eq(%i[pid_wait peer_wait merge])
    end

    # emit_merged_reporters! must run BEFORE purge_worker_dirs!
    # so the reporter Registry consumes the merged top-level snapshot
    # AND writes its terminal/JSON/HTML output before the per-worker
    # parallel_tests_N dirs are removed.
    it 'emits merged reporters before purging the per-worker dirs' do
      ordering = []
      allow(described_class).to receive(:emit_merged_reporters!) { ordering << :emit }
      allow(described_class).to receive(:purge_worker_dirs!) { ordering << :purge }

      described_class.finalize!

      expect(ordering).to eq(%i[emit purge])
    end

    it 'logs and returns false on StandardError — never propagates exit status' do
      allow(described_class).to receive(:merge_snapshot!).and_raise(StandardError, 'disk full')

      expect(described_class.finalize!).to be(false)
      expect(logger).to have_received(:warn).with(/parallel_tests finalize failed/)
    end

    it 'skips ParallelTests.wait_for_other_processes_to_finish when the gem constant is not defined' do
      # last_process? itself short-circuits on `defined?(::ParallelTests)`
      # before line 148 is reached, so stub it to true to isolate the
      # line 148 defensive guard branch.
      allow(described_class).to receive(:last_process?).and_return(true)
      hide_const('ParallelTests')

      expect(described_class.finalize!).to be(true)
      # Both barriers (gem-internal pid wait + our peer-done filesystem
      # check) are independent; the .done-marker barrier still runs.
      expect(described_class).to have_received(:wait_for_peer_done_markers!)
    end
  end

  describe '.emit_merged_reporters!' do
    let(:base_dir) { File.dirname(cache_path) }
    let(:top_report_dir) { File.dirname(report_path) }
    let(:merged_snapshot) { instance_double(TestSift::Storage::Snapshot) }

    before do
      allow(TestSift).to receive_messages(storage_backend: :json,
                                          storage_backend_opts: {})
      allow(TestSift).to receive(:rails?).and_return(false)
    end

    it 'emits the registry against the merged snapshot at the top-level report dir' do
      expect(TestSift::Reporters::Registry).to receive(:emit_all).with(
        hash_including(
          configuration: TestSift,
          snapshot: merged_snapshot,
          report_dir: top_report_dir,
          run_metadata: hash_including(parallel_tests: true, cache_path: base_dir)
        )
      )

      described_class.emit_merged_reporters!(merged_snapshot)
    end

    it 'logs and continues on StandardError (purge / lock cleanup not blocked)' do
      allow(TestSift::Reporters::Registry).to receive(:emit_all).and_raise(StandardError, 'boom')

      expect { described_class.emit_merged_reporters!(merged_snapshot) }.not_to raise_error
      expect(logger).to have_received(:warn).with(/merged reporter emission failed/)
    end
  end

  describe '.merge_snapshot!' do
    let(:schema) { TestSift::Storage::Schema::CURRENT }
    let(:base_dir) { File.dirname(cache_path) }

    before do
      ENV['TEST_ENV_NUMBER'] = '1'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      ENV['PARALLEL_PID_FILE'] = 'current run'
      %w[1 2].each do |worker|
        allow(TestSift).to receive(:cache_path).and_return(File.join(base_dir, "parallel_tests_#{worker}"))
        described_class.touch_done!(snapshot_saved: true)
      end
      allow(TestSift).to receive(:cache_path).and_return(cache_path)
    end

    it 'ignores old worker snapshots and workers that finished without saving' do
      ENV['PARALLEL_PID_FILE'] = 'another run'
      described_class.touch_done!(snapshot_saved: false)
      allow(TestSift::Storage::JsonBackend).to receive(:new)

      expect(described_class.merge_snapshot!).to be_nil
      expect(TestSift::Storage::JsonBackend).not_to have_received(:new)
    end

    it 'is a no-op when no peer directories exist' do
      FileUtils.rm_rf(base_dir)

      expect { described_class.merge_snapshot! }.not_to raise_error
    end

    it 'delegates to JsonBackend#merge_from_peers against the top-level cache dir' do
      backend = instance_double(TestSift::Storage::JsonBackend, merge_from_peers: nil)
      expect(TestSift::Storage::JsonBackend)
        .to receive(:new).with(hash_including(cache_path: base_dir, logger: logger))
        .and_return(backend)

      described_class.merge_snapshot!

      expect(backend).to have_received(:merge_from_peers).with(
        [File.join(base_dir, 'parallel_tests_1'), File.join(base_dir, 'parallel_tests_2')],
        schema_version: schema
      )
    end

    it 'emits a debug log line only when this worker is the narrator' do
      backend = instance_double(TestSift::Storage::JsonBackend, merge_from_peers: nil)
      allow(TestSift::Storage::JsonBackend).to receive(:new).and_return(backend)

      described_class.merge_snapshot!

      expect(logger).to have_received(:debug).with(/merged parallel tests reports/)
    end

    it 'suppresses the debug line for non-narrator workers unless verbose' do
      ENV['TEST_ENV_NUMBER'] = '2'
      backend = instance_double(TestSift::Storage::JsonBackend, merge_from_peers: nil)
      allow(TestSift::Storage::JsonBackend).to receive(:new).and_return(backend)

      described_class.merge_snapshot!

      expect(logger).not_to have_received(:debug)
    end

    it 'reports SQLite collisions across workers without writing a JSON cache' do
      allow(TestSift).to receive_messages(storage_backend: :sqlite, fail_on_duplicates: true)
      %w[a b].each_with_index do |host, i|
        path = File.join(base_dir, "parallel_tests_#{i + 1}")
        entry = { file_name: host, line_number: 4, description: 'shared', rspec_id: host }
        snapshot = TestSift::Storage::Snapshot.new(all_examples: { 'same' => entry })
        backend = instance_double(TestSift::Storage::SqliteBackend, load_graph: snapshot)
        allow(TestSift::Storage::Backend).to receive(:build).with(cache_path: path).and_return(backend)
      end

      expect(described_class.merge_snapshot!).to be_nil
      expect(logger).to have_received(:warn).once.with(a_string_including('a:4 shared', 'b:4 shared'))
      expect(File).not_to exist(File.join(base_dir, 'last_run.json'))
    end
  end

  describe '.merge_coverage!' do
    let(:base_dir) { File.dirname(coverage_path) }

    before do
      ENV['TEST_ENV_NUMBER'] = '1'
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      FileUtils.mkdir_p(File.join(base_dir, 'parallel_tests_1'))
      FileUtils.mkdir_p(File.join(base_dir, 'parallel_tests_2'))
    end

    it 'is a no-op when no peer coverage directories exist' do
      FileUtils.rm_rf(base_dir)

      expect { described_class.merge_coverage! }.not_to raise_error
    end

    it 'merges via Reporters::CoverageJsonReporter.merge_parallel + emits a debug rollup line' do
      allow(TestSift::Reporters::CoverageJsonReporter).to receive(:merge_parallel)
      allow(described_class).to receive(:log_rollups?).and_return(true)
      logger = spy('Logger')
      allow(TestSift).to receive(:logger).and_return(logger)

      described_class.merge_coverage!

      expect(TestSift::Reporters::CoverageJsonReporter).to have_received(:merge_parallel).with(
        peer_paths: [File.join(base_dir, 'parallel_tests_1'), File.join(base_dir, 'parallel_tests_2')],
        output_path: File.join(base_dir, 'coverage.json'),
        logger: logger
      )
      expect(logger).to have_received(:debug).with(/merged parallel tests coverage/)
    end

    it 'suppresses the debug rollup line when log_rollups? is false (non-narrator quiet path)' do
      allow(TestSift::Reporters::CoverageJsonReporter).to receive(:merge_parallel)
      allow(described_class).to receive(:log_rollups?).and_return(false)
      logger = spy('Logger')
      allow(TestSift).to receive(:logger).and_return(logger)

      described_class.merge_coverage!

      expect(TestSift::Reporters::CoverageJsonReporter).to have_received(:merge_parallel)
      expect(logger).not_to have_received(:debug)
    end
  end

  describe '.purge_worker_dirs!' do
    it 'removes the parallel_tests_N subdirs under each tracked base dir' do
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      [cache_path, report_path, coverage_path].each do |path|
        FileUtils.mkdir_p(File.join(File.dirname(path), 'parallel_tests_1'))
        FileUtils.mkdir_p(File.join(File.dirname(path), 'parallel_tests_2'))
      end

      described_class.purge_worker_dirs!

      [cache_path, report_path, coverage_path].each do |path|
        (1..2).each do |n|
          expect(File.directory?(File.join(File.dirname(path), "parallel_tests_#{n}"))).to be(false)
        end
      end
    end

    # Regression for spec/integration/parallel_tests_spec.rb:88 flake
    # on ruby-parallel CI cells: parallel_tests sets
    # PARALLEL_TEST_GROUPS = num_processes (the user-requested process
    # count), not the actual worker count. When the spawned worker
    # count exceeds num_processes (e.g. via spec-count partitioning
    # interactions or shared-runner CPU detection drift), iterating
    # `1..ENV['PARALLEL_TEST_GROUPS']` left worker dirs above that
    # bound behind. Globbing the actual filesystem state is robust.
    it 'sweeps worker dirs whose index exceeds PARALLEL_TEST_GROUPS' do
      ENV['PARALLEL_TEST_GROUPS'] = '2'
      base = File.dirname(cache_path)
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_4'))

      described_class.purge_worker_dirs!

      expect(Dir.glob(File.join(base, 'parallel_tests_*'))).to be_empty
    end

    it 'sweeps worker dirs even when PARALLEL_TEST_GROUPS is unset' do
      base = File.dirname(cache_path)
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_1'))
      FileUtils.mkdir_p(File.join(base, 'parallel_tests_2'))

      described_class.purge_worker_dirs!

      expect(Dir.glob(File.join(base, 'parallel_tests_*'))).to be_empty
    end

    it 'is a no-op when no worker dirs exist' do
      ENV['PARALLEL_TEST_GROUPS'] = '4'
      expect { described_class.purge_worker_dirs! }.not_to raise_error
    end
  end
end
# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/VerifiedDoubles
# rubocop:enable RSpec/MultipleMemoizedHelpers, RSpec/StubbedMock, RSpec/MessageSpies
