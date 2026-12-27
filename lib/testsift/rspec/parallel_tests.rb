# frozen_string_literal: true

require 'digest/md5'
require 'fileutils'
require 'json'
require 'set'

module TestSift
  # Internal RSpec — see {TestSift} for the user-facing surface.
  # @api private
  module RSpec
    # parallel_tests orchestration for the v2 engine.
    #
    # 1.x scattered the parallel-worker glue across `lib/testsift.rb`
    # (`parallel_tests_setup`, `track_parallel_tests_test_env_number`,
    # `run_parallel_tests_exit_tasks`, `merge_parallel_tests_reports`,
    # `parallel_tests_last_process?`, etc). 2.0 collapses them here and
    # rewires the snapshot merge onto `Storage::JsonBackend#merge_from_peers`
    # so any storage backend (including SQLite) gets the merge for free.
    #
    # Responsibilities:
    #   - Detect `TEST_ENV_NUMBER` + `PARALLEL_TEST_GROUPS` env vars.
    #   - Decide the narrator: first process by env convention. Log
    #     rollup lines only on the narrator unless
    #     `TESTSIFT_VERBOSE=true`.
    #   - On the last process, merge per-worker snapshots +
    #     coverage.json, purge `parallel_tests_N/` directories.
    #
    # Graceful degradation: every merge / cleanup step rescues
    # StandardError and logs - a partial or corrupt peer cache must
    # never propagate a non-zero exit into the user's test run.
    module ParallelTests
      # Internal constant.
      # @api private
      LOCK_ENCODING = 'UTF-8'

      # Per-worker boot/done breadcrumbs written to each worker's
      # `parallel_tests_N/` cache dir. The elected worker uses these
      # at finalize time to verify every booted peer has reached the
      # end of its at_exit before merge + purge:
      #
      #   .boot — written at setup! time (very early, before any
      #           cache write). Source-of-truth for "this worker
      #           ever booted past TestSift.start".
      #   .done — written at finalize entry, AFTER per-worker
      #           run_finalize + emit_coverage_json. Must be the
      #           last write our code does into parallel_tests_N/
      #           on the worker side - the elected reads its
      #           presence as "this peer is fully flushed".
      #
      # Verification path: see `wait_for_peer_done_markers!`. Without
      # this the elected trusted only `wait_for_other_processes_to_finish`'s
      # pid-file barrier, which observed evidence on GHA Linux x86_64
      # showed could return before a sibling had flushed - leaving a
      # straggler `parallel_tests_N/` after purge (failing
      # spec/integration/parallel_tests_spec.rb:88 intermittently).
      BOOT_MARKER_FILENAME = '.testsift_boot'
      # Internal constant.
      # @api private
      DONE_MARKER_FILENAME = '.testsift_done'

      # Bound on the elected worker's wait for missing .done markers.
      # 5s comfortably exceeds the at_exit tail of any well-behaved
      # peer; on timeout we log + proceed (graceful degradation: a
      # truly-crashed peer must not pin the elected forever).
      PEER_DONE_DEADLINE_SECONDS = 5

      # Internal helper for the tracer pipeline.
      # @api private
      def self.active?
        ::ENV.key?('TEST_ENV_NUMBER') && ::ENV.key?('PARALLEL_TEST_GROUPS')
      end

      def self.uncoordinated_worker?
        ::ENV.key?('TEST_ENV_NUMBER') && !::ENV.key?('PARALLEL_TEST_GROUPS')
      end

      # Narrator = first process. TEST_ENV_NUMBER is either '' or '1'
      # for the first worker under parallel_tests; otherwise '2', '3',
      # etc. When the gem is not running under parallel_tests, the
      # single process is its own narrator.
      def self.narrator?
        return true unless active?

        value = ::ENV.fetch('TEST_ENV_NUMBER', '').to_s
        value.empty? || value == '1'
      end

      # Internal helper for the tracer pipeline.
      # @api private
      def self.verbose?
        ::ENV.fetch('TESTSIFT_VERBOSE', nil) == 'true'
      end

      # True iff this worker should emit rollup log lines. Per-example
      # RSpec output (dots, failures, durations) is unaffected - that's
      # RSpec's own Reporter, not this module.
      def self.log_rollups?
        verbose? || narrator?
      end

      def self.setup!
        return false unless active?

        require 'parallel_tests' unless defined?(::ParallelTests)
        track_test_env_number!
        touch_boot!
        true
      rescue LoadError => e
        TestSift.logger.error("Failed to load parallel_tests gem (#{e.class}: #{e.message})")
        false
      end

      # Write `parallel_tests_N/.testsift_boot` with this worker's
      # pid + TEST_ENV_NUMBER + timestamp. Source-of-truth for "this
      # worker booted past TestSift.start", consumed by the elected
      # worker's finalize-time peer enumeration. Idempotent: a re-run
      # of setup! overwrites with current values.
      def self.touch_boot!
        ::FileUtils.mkdir_p(TestSift.cache_path)
        ::File.write(
          ::File.join(TestSift.cache_path, BOOT_MARKER_FILENAME),
          ::JSON.generate(
            pid: ::Process.pid,
            test_env_number: ::ENV.fetch('TEST_ENV_NUMBER', ''),
            started_at: ::Time.now.utc.iso8601
          )
        )
      rescue StandardError => e
        TestSift.logger.warn(
          "TestSift: failed to write boot marker (#{e.class}: #{e.message})"
        )
      end

      def self.selected_groups?
        ENV['PARALLEL_TEST_GROUPS'] == '1' && ENV.key?('PARALLEL_PID_FILE')
      end

      def self.invocation_id
        Digest::MD5.hexdigest(ENV.fetch('PARALLEL_PID_FILE'))
      end

      def self.peer_example_ids(ids, wait:)
        count = Integer(ENV.fetch('PARALLEL_TEST_GROUPS'))
        return nil if count == 1

        marker = ".testsift_ids_#{invocation_id}"
        path = File.join(TestSift.cache_path, marker)
        File.write("#{path}.tmp", JSON.generate(ids))
        File.rename("#{path}.tmp", path)
        return Set.new unless wait

        read_peer_ids(marker, count)
      rescue StandardError => e
        TestSift.logger.warn("TestSift could not verify peers (#{e.message}). Running all selected examples.")
        nil
      end

      def self.read_peer_ids(marker, count)
        base = File.dirname(TestSift.cache_path)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
        loop do
          dirs = peer_dirs_with_marker(base, marker)
          if dirs.size == count
            peers = dirs - [TestSift.cache_path]
            return peers.each_with_object(Set.new) { |dir, ids| ids.merge(JSON.load_file(File.join(dir, marker))) }
          end
          raise 'missing worker identities' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.01
        end
      end

      def self.finalize!(snapshot_saved: false)
        return false unless active?

        touch_done!(snapshot_saved: snapshot_saved)
        return finish_selected_group if selected_groups?
        return false unless last_process?

        ::ParallelTests.wait_for_other_processes_to_finish if defined?(::ParallelTests)
        wait_for_peer_done_markers!
        publish_results!
        true
      rescue StandardError => e
        TestSift.logger.warn(
          "TestSift: parallel_tests finalize failed (#{e.class}: #{e.message})"
        )
        false
      end

      def self.publish_results!(provisional: false)
        merged = merge_snapshot!
        merge_coverage! unless TestSift.simplecov?
        emit_merged_reporters!(merged) if merged
        return if provisional

        purge_worker_dirs!
        remove_lock_file!
      end

      def self.finish_selected_group
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
        loop do
          result = record_completion(deadline)
          return result unless result == :waiting

          sleep 0.01
        end
      end

      def self.record_completion(deadline)
        File.open(TestSift.lock_file, 'a+') do |file|
          file.flock(File::LOCK_EX)
          file.rewind
          workers = registered_workers(file)
          workers[Process.pid] = 'done'
          last = !workers.value?('started')
          provisional = last && missing_registrations?(workers)
          next :waiting if provisional && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

          file.puts("#{invocation_id} #{Process.pid} done")
          publish_results!(provisional: provisional) if last
          last
        end
      end

      def self.registered_workers(file)
        file.each_line.with_object({}) do |line, workers|
          run, pid, state = line.split
          workers[pid.to_i] = state if run == invocation_id
        end
      end

      def self.missing_registrations?(workers)
        pids = ::ParallelTests.pids.all
        !pids.include?(Process.pid) || pids.any? { |pid| !workers.key?(pid) }
      rescue JSON::ParserError, Errno::ENOENT
        true
      end

      def self.touch_done!(snapshot_saved: false)
        ::FileUtils.mkdir_p(TestSift.cache_path)
        ::File.write(
          ::File.join(TestSift.cache_path, DONE_MARKER_FILENAME),
          [::Time.now.utc.iso8601, (invocation_id if snapshot_saved)].compact.join("\n")
        )
      rescue StandardError => e
        TestSift.logger.warn(
          "TestSift: failed to write done marker (#{e.class}: #{e.message})"
        )
      end

      # Block until every peer that wrote `.boot` has also written
      # `.done`, or the deadline elapses. Polled at 50ms — fine
      # enough that the typical "barrier returned a tick early" case
      # closes within one or two polls, coarse enough not to dominate
      # CPU.
      #
      # On timeout we log a warn and proceed: a peer that never wrote
      # `.done` either crashed (then its dir is orphan content; the
      # subsequent `purge_worker_dirs!` cleans it) or is genuinely
      # hung (the elected can't fix that — we choose merge correctness
      # over indefinite wait).
      def self.wait_for_peer_done_markers!
        base_dir = ::File.dirname(TestSift.cache_path)
        deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + PEER_DONE_DEADLINE_SECONDS

        loop do
          missing = peer_dirs_missing_done(base_dir)
          return if missing.empty?

          if ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) >= deadline
            TestSift.logger.warn(
              'TestSift: peers booted without finishing within ' \
              "#{PEER_DONE_DEADLINE_SECONDS}s: #{missing.inspect}; " \
              'proceeding (peer dirs will be purged regardless of completion state)'
            )
            return
          end

          sleep 0.05
        end
      end

      # Set difference of `.boot`-bearing peer dirs and `.done`-bearing
      # peer dirs under `base_dir`. A returned entry means "this peer
      # registered but hasn't signaled completion yet" — either still
      # mid-flush, or crashed.
      def self.peer_dirs_missing_done(base_dir)
        boot_dirs = peer_dirs_with_marker(base_dir, BOOT_MARKER_FILENAME)
        done_dirs = peer_dirs_with_marker(base_dir, DONE_MARKER_FILENAME)
        boot_dirs - done_dirs
      end

      # Internal helper for the tracer pipeline.
      # @api private
      def self.peer_dirs_with_marker(base_dir, marker_filename)
        paths = ::Dir.glob(::File.join(base_dir, 'parallel_tests_*', marker_filename))
        paths.map { |path| ::File.dirname(path) }
      end

      # Emit reporters against the merged top-level snapshot
      # so the user gets one terminal summary + one JSON report + one
      # HTML report at the canonical (non-`parallel_tests_N`) path.
      # Wrapped in its own rescue so a failed reporter never blocks
      # purge / lock cleanup downstream.
      def self.emit_merged_reporters!(merged_snapshot)
        base_dir = ::File.dirname(TestSift.cache_path)
        top_report_dir = ::File.dirname(TestSift.report_path)
        ::FileUtils.mkdir_p(top_report_dir)

        TestSift::Reporters::Registry.emit_all(
          configuration: TestSift,
          snapshot: merged_snapshot,
          report_dir: top_report_dir,
          run_metadata: build_merged_run_metadata(base_dir)
        )
      rescue StandardError => e
        TestSift.logger.warn(
          "TestSift: merged reporter emission failed (#{e.class}: #{e.message})"
        )
      end

      # Internal helper for the tracer pipeline.
      # @api private
      def self.build_merged_run_metadata(base_dir)
        {
          pid: Process.pid,
          run_time: nil,
          started_at: nil,
          cache_path: base_dir,
          parallel_tests: true,
          rails: TestSift.rails?
        }
      end

      # Internal helper for the tracer pipeline.
      # @api private
      def self.track_test_env_number!
        ::File.open(TestSift.lock_file, ::File::RDWR | ::File::CREAT, 0o644) do |f|
          f.flock(::File::LOCK_EX)

          if selected_groups?
            f.seek(0, IO::SEEK_END)
            f.puts("#{invocation_id} #{Process.pid} started")
            next
          end

          test_num = [f.read.to_i, ::ENV.fetch('TEST_ENV_NUMBER').to_i].max

          f.rewind
          f.write("#{test_num}\n")
          f.flush
          f.truncate(f.pos)
        end
      end

      def self.last_process?
        return false unless active?
        return false unless defined?(::ParallelTests)

        ::ParallelTests.first_process?
      end

      # Internal helper for the tracer pipeline.
      # @api private
      def self.remove_lock_file!
        ::FileUtils.rm_f(TestSift.lock_file)
      end

      # parallel_tests sets `PARALLEL_TEST_GROUPS = num_processes.to_s`
      # for each child, where `num_processes` is the user-requested
      # process count (Parallel.processor_count by default) - NOT the
      # number of workers actually spawned. When `num_processes` and
      # the spawned-worker count diverge (e.g. when the spec count caps
      # the partition below the CPU count, or when shared-runner
      # cgroup throttling shifts the visible CPU count between when
      # the parent computed `num_processes` and the spec count is
      # observed), iterating `1..ENV['PARALLEL_TEST_GROUPS']` either
      # over-iterates (cheap; rm_rf on a non-existent path is a no-op)
      # or UNDER-iterates (expensive; merge skips peers + purge leaves
      # `parallel_tests_N` stragglers behind, breaking the integration
      # spec at `spec/integration/parallel_tests_spec.rb:88`).
      #
      # Glob the actual filesystem state rather than reconstructing dir
      # names from an env var with surprising semantics. The directory
      # IS the source of truth for which workers ran. The wait at
      # `finalize!` (`wait_for_other_processes_to_finish`) guarantees
      # every other worker's at_exit has flushed its `parallel_tests_N`
      # tree before this method runs, so the glob captures every peer.
      def self.peer_paths_for(base_dir)
        ::Dir.glob(::File.join(base_dir, 'parallel_tests_*')).select do |path|
          ::File.directory?(path)
        end
      end

      def self.merge_snapshot!
        base_dir = ::File.dirname(TestSift.cache_path)
        peer_paths = peer_dirs_with_marker(base_dir, DONE_MARKER_FILENAME).select do |path|
          File.readlines(File.join(path, DONE_MARKER_FILENAME), chomp: true)[1] == invocation_id
        end
        return if peer_paths.empty?
        return warn_sqlite_duplicates(peer_paths) unless TestSift.storage_backend == :json

        starting = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        top = TestSift::Storage::JsonBackend.new(
          cache_path: base_dir, logger: TestSift.logger,
          retention_local_count: TestSift.cache_retention_local_count,
          warn_per_file_mb: TestSift.cache_size_warn_per_file_mb,
          warn_total_mb: TestSift.cache_size_warn_total_mb,
          serializer: TestSift.storage_backend_opts[:serializer] || :json
        )
        merged = top.merge_from_peers(peer_paths, schema_version: TestSift::Storage::Schema::CURRENT)

        ending = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        elapsed = TestSift::TimeFormatter.format_time(ending - starting)

        TestSift.logger.debug("TestSift merged parallel tests reports (took #{elapsed})") if log_rollups?
        merged
      end

      def self.warn_sqlite_duplicates(paths)
        snapshots = paths.filter_map do |path|
          backend = TestSift::Storage::Backend.build(cache_path: path)
          backend.load_graph(schema_version: TestSift::Storage::Schema::CURRENT)
        end
        _, duplicates = TestSift::Storage::Snapshot.merge_examples(snapshots)
        TestSift::Reporters::Registry.new(configuration: TestSift).warn_duplicates(duplicates)
        nil
      end

      # Merge per-worker coverage.json files into a top-level coverage.json.
      # Routed through Reporters::CoverageJsonReporter.merge_parallel
      # (replaces the legacy CoverageMerger + CoverageWriter pair).
      def self.merge_coverage!
        base_dir = ::File.dirname(TestSift.coverage_path)
        peer_paths = peer_paths_for(base_dir)
        return if peer_paths.empty?

        starting = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        TestSift::Reporters::CoverageJsonReporter.merge_parallel(
          peer_paths: peer_paths,
          output_path: ::File.join(base_dir, 'coverage.json'),
          logger: TestSift.logger
        )

        ending = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        elapsed = TestSift::TimeFormatter.format_time(ending - starting)

        TestSift.logger.debug("TestSift merged parallel tests coverage (took #{elapsed})") if log_rollups?
      end

      # Sweep every `parallel_tests_*` subdirectory under each managed
      # base path. Globbing matches the same source-of-truth contract
      # documented on `peer_paths_for`: the directories that actually
      # exist are exactly the workers that ran, regardless of what
      # PARALLEL_TEST_GROUPS reports.
      def self.purge_worker_dirs!
        [TestSift.cache_path, TestSift.coverage_path, TestSift.report_path].each do |path|
          base_dir = ::File.dirname(path)
          ::Dir.glob(::File.join(base_dir, 'parallel_tests_*')).each do |worker_dir|
            ::FileUtils.rm_rf(worker_dir)
          end
        end
      end
    end
  end
end
