# frozen_string_literal: true

require 'set'

require 'testsift/rspec/runner_hook'

# Unit coverage for TestSift::RSpec::RunnerHook. Uses an anonymous
# class for the prepend target so installation onto the real
# RSpec::Core::Runner (which already happened at spec_helper load
# time) doesn't leak into the assertions.
#
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/VerifiedDoubles
# rubocop:disable RSpec/MultipleMemoizedHelpers, Style/MultilineBlockChain
RSpec.describe TestSift::RSpec::RunnerHook do
  let(:runner_class) do
    Class.new do
      attr_reader :super_calls

      def initialize
        @super_calls = []
      end

      def run_specs(example_groups)
        @super_calls << example_groups
        :super_result
      end
    end.tap { |c| c.prepend(described_class) }
  end

  let(:runner)     { runner_class.new }
  let(:engine)     { double('Engine') }
  let(:logger)     { spy('logger') }
  let(:world)      { double('RSpec.world') }

  let(:example_group) { double('ExampleGroup', examples: []) }
  let(:example_metadata) { { file_path: 'spec/foo_spec.rb' } }
  let(:example) do
    double('Example', id: 'spec/foo_spec.rb[1:1]', metadata: example_metadata, description: 'does things',
                      example_group: double('EG', parent_groups: [example_group]))
  end
  let(:tracer_example) { { example_id: 'ex1' } }

  before do
    allow(RSpec).to receive(:world).and_return(world)
    allow(TestSift).to receive(:running=)
    allow(TestSift).to receive(:no_examples=)
    allow(TestSift).to receive_messages(engine: engine, logger: logger,
                                        ignore_spec_file?: false)
    allow(TestSift::Example).to receive(:from).and_return(tracer_example)
    allow(TestSift::RSpec::Metadata).to receive(:tracks_for).and_return(files: Set.new, env: Set.new)
    allow(engine).to receive_messages(run_example?: true, run_example_reason: 'No cache',
                                      duplicate_examples: {})
    allow(engine).to receive(:register_example)
    allow(engine).to receive(:register_tracks)
    allow(engine).to receive(:apply_env_filter_decisions)
    allow(engine).to receive(:on_example_skipped)
    allow(engine).to receive(:deregister_duplicate_examples)
  end

  describe '#run_specs' do
    context 'when the engine is absent (graceful degrade)' do
      before { allow(TestSift).to receive(:engine).and_return(nil) }

      it 'calls super directly without touching RSpec.world' do
        allow(world).to receive(:example_count).and_return(42) # unused in this path

        result = runner.run_specs([:group1])

        expect(result).to eq(:super_result)
        expect(runner.super_calls).to eq([[:group1]])
      end
    end

    context 'when there are zero examples' do
      before { allow(world).to receive(:example_count).and_return(0) }

      it 'publishes an empty selection to peers without waiting' do
        allow(TestSift).to receive(:parallel_tests?).and_return(true)
        allow(TestSift::RSpec::ParallelTests).to receive(:peer_example_ids)
        runner.run_specs([])
        expect(TestSift::RSpec::ParallelTests).to have_received(:peer_example_ids).with([], wait: false)
      end

      it 'flips the no_examples + running flags and returns the exit code from super' do
        expect(runner.run_specs([:group_a])).to eq(:super_result)
        expect(TestSift).to have_received(:running=).with(true)
        expect(TestSift).to have_received(:no_examples=).with(true)
        expect(runner.super_calls).to eq([[:group_a]])
      end
    end

    context 'when duplicate examples are detected' do
      let(:colliding_metadata) { { file_path: 'spec/user_spec.rb' } }
      let(:unique_metadata) { { file_path: 'spec/user_spec.rb' } }
      let(:colliding_example) do
        double('CollidingExample', id: 'a', metadata: colliding_metadata, description: 'collides',
                                   example_group: double('EG', parent_groups: [example_group]))
      end
      let(:unique_example) do
        double('UniqueExample', id: 'b', metadata: unique_metadata, description: 'is unique',
                                example_group: double('EG', parent_groups: [example_group]))
      end

      before do
        allow(world).to receive(:example_count).and_return(2, 2)
        allow(world).to receive(:filtered_examples)
          .and_return(example_group => [colliding_example, unique_example])
        allow(world).to receive(:instance_variable_set)
        allow(TestSift::Example).to receive(:from).with(colliding_example)
          .and_return(example_id: 'dup-id')
        allow(TestSift::Example).to receive(:from).with(unique_example)
          .and_return(example_id: 'unique-id')
        allow(engine).to receive(:duplicate_examples).and_return('dup-id' => [{}, {}])
      end

      it 'runs collisions without tracking them, even if the engine would skip their identity' do
        allow(engine).to receive(:run_example?).with('dup-id').and_return(false)
        runner.run_specs([:original])

        expect(world).to have_received(:instance_variable_set)
          .with(:@filtered_examples, example_group => [colliding_example, unique_example])
        expect(colliding_metadata).not_to have_key(:testsift_example_id)
        expect(engine).not_to have_received(:on_example_skipped)
        expect(runner.super_calls.last).to eq([example_group])
      end

      it 'keeps a group of only duplicates' do
        allow(world).to receive(:filtered_examples).and_return(example_group => [colliding_example])

        runner.run_specs([:original])

        expect(runner.super_calls.last).to eq([example_group])
      end

      it 'keeps the top-level group and an empty list for intermediate groups' do
        leaf = double('LeafGroup', examples: [])
        allow(world).to receive(:filtered_examples).and_return(leaf => [colliding_example, unique_example])

        runner.run_specs([:original])

        expect(runner.super_calls.last).to eq([example_group])
        expect(world).to have_received(:instance_variable_set).with(:@filtered_examples, anything) do |_, selected|
          expect(selected[leaf]).to eq([colliding_example, unique_example])
          expect(selected[example_group]).to eq([])
        end
      end
    end

    context 'when examples are tracked and the engine schedules a run' do
      before do
        allow(world).to receive(:example_count).and_return(2, 1)
        allow(world).to receive(:filtered_examples).and_return(example_group => [example])
        allow(world).to receive(:instance_variable_set)
      end

      it 'registers the example, updates metadata, and delegates to super with the filtered set' do
        runner.run_specs([])

        expect(engine).to have_received(:register_example)
          .with(hash_including(run_reason: 'No cache', rspec_id: 'spec/foo_spec.rb[1:1]'))
        expect(example_metadata).to include(testsift_example_id: 'ex1')
        expect(example_metadata[:description]).to include('(No cache)')
        expect(world).to have_received(:instance_variable_set)
          .with(:@filtered_examples, hash_including(example_group => [example]))
        expect(world).to have_received(:instance_variable_set)
          .with(:@example_groups, [example_group])
        expect(runner.super_calls.last).to eq([example_group])
        expect(logger).to have_received(:info).with(/TestSift is running 1 examples/)
      end
    end

    context 'when the engine filters an example out' do
      before do
        allow(world).to receive(:example_count).and_return(1, 0)
        allow(world).to receive(:filtered_examples).and_return(example_group => [example])
        allow(world).to receive(:instance_variable_set)
        allow(engine).to receive(:run_example?).with('ex1').and_return(false)
        allow(RSpec.configuration).to receive(:files_to_run).and_return(['spec/foo_spec.rb'])
        example_metadata[:absolute_file_path] = File.expand_path('spec/foo_spec.rb')
      end

      context 'with a warm cache on a parallel worker' do
        before do
          allow(TestSift).to receive(:parallel_tests?).and_return(true)
          allow(engine).to receive(:previous_snapshot_loaded?).and_return(true)
        end

        it 'runs a directly assigned example also loaded by another worker' do
          allow(TestSift::RSpec::ParallelTests).to receive(:peer_example_ids).with(['ex1'], wait: true)
            .and_return(Set['ex1'])
          runner.run_specs([])
          expect(engine).not_to have_received(:on_example_skipped)
          expect(tracer_example[:run_reason]).to eq('Unverified example identity')
        end

        it 'runs every selected example if the peer list is unavailable' do
          allow(TestSift::RSpec::ParallelTests).to receive(:peer_example_ids).and_return(nil)
          runner.run_specs([])
          expect(engine).not_to have_received(:on_example_skipped)
          expect(runner.super_calls.last).to eq([example_group])
        end

        it 'skips examples unique to this worker' do
          allow(TestSift::RSpec::ParallelTests).to receive(:peer_example_ids).and_return(Set['other'])
          runner.run_specs([])
          expect(engine).to have_received(:on_example_skipped).with('ex1')
        end
      end

      it 'can skip a shared example whose identity includes its host' do
        example_metadata[:absolute_file_path] = File.expand_path('spec/helper.rb')
        tracer_example[:shared_group] = ['./spec/foo_spec.rb']
        runner.run_specs([])
        expect(engine).to have_received(:on_example_skipped).with('ex1')
      end

      it 'can reuse a helper example from the same known host in a serial run' do
        tracer_example.merge!(file_name: '/helper.rb', rerun_file_name: '/foo_spec.rb')
        runner.run_specs([])
        expect(engine).to have_received(:on_example_skipped).with('ex1')
      end

      it 'registers the discovered example before notifying the engine of the skip' do
        runner.run_specs([])

        expect(engine).to have_received(:on_example_skipped).with('ex1')
        expect(engine).to have_received(:register_example)
      end
    end

    context 'when per-example tracks metadata is present' do
      before do
        allow(world).to receive(:example_count).and_return(1, 1)
        allow(world).to receive(:filtered_examples).and_return(example_group => [example])
        allow(world).to receive(:instance_variable_set)
      end

      it 'registers non-empty tracks metadata on the engine (Pass 1)' do
        allow(TestSift::RSpec::Metadata).to receive(:tracks_for).with(example).and_return(
          files: Set.new(['config/*.yml']), env: Set.new(['API_KEY'])
        )

        runner.run_specs([])

        expect(engine).to have_received(:register_tracks)
          .with('ex1', hash_including(files: Set.new(['config/*.yml']), env: Set.new(['API_KEY'])))
      end

      it 'skips register_tracks when both tracks sets are empty' do
        runner.run_specs([])

        expect(engine).not_to have_received(:register_tracks)
      end

      it 'registers every discovered test before ENV decisions and selection' do
        second = double('SecondExample', id: 'second', metadata: { file_path: 'spec/bar_spec.rb' },
                                         description: 'another', example_group: example.example_group)
        allow(world).to receive(:filtered_examples).and_return(example_group => [example, second])
        allow(TestSift::Example).to receive(:from).with(second).and_return(example_id: 'ex2')
        runner.run_specs([])

        expect(engine).to have_received(:register_example).with(hash_including(example_id: 'ex1')).ordered
        expect(engine).to have_received(:register_example).with(hash_including(example_id: 'ex2')).ordered
        expect(engine).to have_received(:apply_env_filter_decisions).ordered
        expect(engine).to have_received(:run_example?).with('ex1').ordered
        expect(engine).to have_received(:run_example?).with('ex2').ordered
      end

      it 'checks excluded siblings for collisions without running them or registering unrelated examples' do
        sibling = double('Sibling', metadata: example_metadata.dup)
        other = double('Other', metadata: example_metadata.dup)
        allow(example_group).to receive(:examples).and_return([example, sibling, other])
        allow(TestSift::Example).to receive(:from).with(sibling).and_return(example_id: 'ex1', line_number: 2)
        allow(TestSift::Example).to receive(:from).with(other).and_return(example_id: 'other')

        runner.run_specs([])

        expect(engine).to have_received(:register_example).with(hash_including(line_number: 2))
        expect(engine).not_to have_received(:register_example).with(hash_including(example_id: 'other'))
        expect(world).to have_received(:instance_variable_set).with(:@filtered_examples, example_group => [example])
      end

      it 'leaves ignored spec files out of the excluded sibling check' do
        ignored = double('Ignored', metadata: { file_path: 'ignored.rb' })
        allow(example_group).to receive(:examples).and_return([example, ignored])
        allow(TestSift).to receive(:ignore_spec_file?).with('ignored.rb').and_return(true)

        runner.run_specs([])

        expect(TestSift::Example).not_to have_received(:from).with(ignored)
      end

      it 'does not read tracks for ignored spec files' do
        allow(TestSift).to receive(:ignore_spec_file?).with('spec/foo_spec.rb').and_return(true)

        runner.run_specs([])

        expect(TestSift::RSpec::Metadata).not_to have_received(:tracks_for)
        expect(engine).not_to have_received(:register_tracks)
      end

      it 'computes Example.from only once per example (Pass 1 caches into Pass 2)' do
        runner.run_specs([])

        expect(TestSift::Example).to have_received(:from).once
      end
    end

    context 'when an example matches ignore_spec_files' do
      before do
        allow(TestSift).to receive(:ignore_spec_file?).with('spec/foo_spec.rb').and_return(true)
        allow(world).to receive(:example_count).and_return(1, 1)
        allow(world).to receive(:filtered_examples).and_return(example_group => [example])
        allow(world).to receive(:instance_variable_set)
      end

      it 'passes the example through without registering or hashing it' do
        runner.run_specs([])

        expect(TestSift::Example).not_to have_received(:from)
        expect(engine).not_to have_received(:register_example)
        expect(engine).not_to have_received(:on_example_skipped)
        expect(example_metadata).not_to include(:testsift_example_id)
        expect(world).to have_received(:instance_variable_set)
          .with(:@filtered_examples, hash_including(example_group => [example]))
      end
    end
  end
end
# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/VerifiedDoubles
# rubocop:enable RSpec/MultipleMemoizedHelpers, Style/MultilineBlockChain
