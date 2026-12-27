# frozen_string_literal: true

require_relative 'metadata'

module TestSift
  # Internal RSpec — see {TestSift} for the user-facing surface.
  # @api private
  module RSpec
    # Prepended onto `RSpec::Core::Runner` by
    # `TestSift::RSpec::Installation.install!`. Replaces the 1.x
    # `TestSift::RSpecRunner` singleton-class prepend that the
    # ObjectSpace loop in `setup_rspec?` used to install.
    module RunnerHook
      # Internal method on the tracer pipeline.
      # @api private
      def run_specs(example_groups)
        return super unless TestSift.engine

        actual_count = ::RSpec.world.example_count
        return super if _testsift_no_examples?(actual_count)

        starting = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        filtered_examples_map, filtered_example_groups = _testsift_build_filter_decision

        ::RSpec.world.instance_variable_set(:@filtered_examples, filtered_examples_map)
        ::RSpec.world.instance_variable_set(:@example_groups, filtered_example_groups)

        current_count = ::RSpec.world.example_count
        ending = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        elapsed = TestSift::TimeFormatter.format_time(ending - starting)

        TestSift.logger.info <<-EXAMPLES.strip.gsub(/\s+/, ' ')
          TestSift is running #{current_count} examples (actual: #{actual_count},
          skipped: #{actual_count - current_count}) (took #{elapsed})
        EXAMPLES

        TestSift.running = true

        super(filtered_example_groups)
      end

      private

      # Internal method on the tracer pipeline.
      # @api private
      def _testsift_no_examples?(actual_count)
        return false unless actual_count.zero?

        ParallelTests.peer_example_ids([], wait: false) if TestSift.parallel_tests?
        TestSift.running = true
        TestSift.no_examples = true
      end

      def _testsift_build_filter_decision
        # RSpec::Core::World#example_count calls .size even for groups with no direct examples.
        to_run = Hash.new { |hash, group| hash[group] = [] }
        groups = Set.new
        engine = TestSift.engine
        tracer_cache = {}.compare_by_identity

        _testsift_register_examples(engine, tracer_cache)
        engine.apply_env_filter_decisions
        engine.deregister_duplicate_examples
        if TestSift.parallel_tests?
          ids = tracer_cache.values.map { |entry| entry[:example_id] }
          @_peer_ids = ParallelTests.peer_example_ids(ids, wait: engine.previous_snapshot_loaded?)
        end

        ::RSpec.world.filtered_examples.each_pair do |group, examples|
          examples.each do |example|
            next unless _testsift_run_example?(engine, example, tracer_cache[example])

            to_run[group] << example
            groups << example.example_group.parent_groups.last
          end
        end

        [to_run, groups.to_a]
      end

      def _testsift_run_example?(engine, example, tracer_example)
        return true unless tracer_example

        example_id = tracer_example[:example_id]
        return true if engine.duplicate_examples.key?(example_id)

        example.metadata[:testsift_example_id] = example_id
        unless engine.run_example?(example_id)
          if _testsift_uncertain_identity?(example, tracer_example)
            tracer_example[:run_reason] = 'Unverified example identity'
            return true
          end

          engine.on_example_skipped(example_id)
          return false
        end

        run_reason = engine.run_example_reason(example_id)
        tracer_example[:run_reason] = run_reason
        example.metadata[:description] = "#{example.description} (#{run_reason})"
        true
      end

      def _testsift_uncertain_identity?(example, entry)
        return true if TestSift.parallel_tests? && (@_peer_ids.nil? || @_peer_ids.include?(entry[:example_id]))

        return false if entry[:file_name] != entry[:rerun_file_name]

        files = @_testsift_files ||= ::RSpec.configuration.files_to_run.to_set { |file| File.expand_path(file) }
        return false if files.include?(example.metadata[:absolute_file_path])

        entry[:shared_group].none? { |path| files.include?(File.expand_path(path)) }
      end

      def _testsift_register_examples(engine, tracer_cache)
        excluded = []
        ::RSpec.world.filtered_examples.each_pair do |group, examples|
          excluded.concat(group.examples - examples) if group.examples.size > examples.size
          examples.each do |example|
            next if TestSift.ignore_spec_file?(example.metadata[:file_path])

            tracer_example = TestSift::Example.from(example)
            tracer_example[:rspec_id] = example.id
            example_id = tracer_example[:example_id]
            tracer_cache[example] = tracer_example
            engine.register_example(tracer_example)

            tracks = TestSift::RSpec::Metadata.tracks_for(example)
            next if tracks[:files].empty? && tracks[:env].empty?

            engine.register_tracks(example_id, tracks)
          end
        end
        _testsift_check_excluded_siblings(engine, tracer_cache, excluded) unless excluded.empty?
      end

      def _testsift_check_excluded_siblings(engine, tracer_cache, excluded)
        selected_ids = tracer_cache.each_value.to_set { |entry| entry[:example_id] }
        excluded.each do |example|
          next if TestSift.ignore_spec_file?(example.metadata[:file_path])

          entry = TestSift::Example.from(example)
          engine.register_example(entry) if selected_ids.include?(entry[:example_id])
        end
      end
    end
  end
end
