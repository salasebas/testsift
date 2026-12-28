# frozen_string_literal: true

require 'json'
require 'set'

module DefinitionMap
  POLICIES = %w[loaded coverage coverage-or-all opened ancestors described instantiated fallback].freeze

  # Constant => files that open it, from TracePoint(:class). The :end event closes
  # each body so an executed line maps to the innermost class around it.
  class Definitions
    Opening = Struct.new(:owner, :first_line, :last_line)

    attr_reader :openings

    def initialize(root)
      @prefix = "#{root}/"
      @openings = Hash.new { |hash, path| hash[path] = [] }
      @files = {}.compare_by_identity
      @reached = {}.compare_by_identity
      @open = Hash.new { |hash, thread| hash[thread] = [] }.compare_by_identity
    end

    def start
      TracePoint.new(:class, :end) { |trace| record(trace) }.enable
    end

    def opened_in(paths)
      paths.flat_map { |path| openings.key?(path) ? openings[path].map(&:owner) : [] }.uniq
    end

    def executed_in(lines)
      lines.flat_map do |path, counts|
        next [] unless openings.key?(path)

        counts.keys.filter_map { |index| innermost(openings[path], index + 1) }
      end.uniq
    end

    def files_reached_by(owners)
      owners.each_with_object(Set.new) { |owner, files| files.merge(reached(owner)) }
    end

    private

    def record(trace)
      return unless trace.path.start_with?(@prefix)

      owner = trace.self
      owner = owner.attached_object if owner.singleton_class?
      return unless owner.is_a?(Module)

      trace.event == :class ? enter(owner, trace) : leave(owner, trace)
    end

    def enter(owner, trace)
      opening = Opening.new(owner, trace.lineno, Float::INFINITY)
      @open[Thread.current] << opening
      openings[trace.path] << opening
      (@files[owner] ||= Set.new) << trace.path
      @reached.clear
    end

    # A body that raises never reports :end, so skip openings left behind by it.
    def leave(owner, trace)
      stack = @open[Thread.current]
      stack.pop while stack.any? && !stack.last.owner.equal?(owner)
      stack.pop&.last_line = trace.lineno
    end

    def innermost(candidates, line)
      candidates.select { |opening| line.between?(opening.first_line, opening.last_line) }.max_by(&:first_line)&.owner
    end

    def reached(owner)
      @reached[owner] ||= (owner.ancestors + owner.singleton_class.ancestors)
        .filter_map { |ancestor| @files[ancestor] }.reduce(Set.new, :merge)
    end
  end

  module Observed
    class << self
      attr_accessor :definitions, :example, :boot_files
      attr_reader :records, :instantiated

      def begin_example(example)
        self.boot_files ||= Coverage.peek_result.keys
        self.example = example
        @records ||= {}
        @instantiated = Set.new
        subscribe
      end

      def subscribe
        return if @subscribed || !defined?(ActiveSupport::Notifications)

        @subscribed = true
        ActiveSupport::Notifications.subscribe('instantiation.active_record') do |*, payload|
          @instantiated&.add(payload.fetch(:class_name))
        end
      end

      def described
        [example.metadata[:described_class]].grep(Module)
      end

      def instantiated_classes
        instantiated.filter_map { |name| Object.const_get(name) if Object.const_defined?(name) }
      end
    end
  end

  # Saves what each policy would attribute. TestSift itself runs unchanged.
  module Recorder
    def attribute_to_example(example_id, inputs)
      super
      executed = @examples_coverage.fetch(example_id)
      other = inputs.reject { |input| input.kind == :ruby }.to_set(&:path)
      Observed.records[Observed.example.id] = policies(executed, other).merge('loaded' => inputs.to_set(&:path))
    end

    def policies(executed, other)
      map = Observed.definitions
      coverage = other | executed.keys
      ancestors = coverage | map.files_reached_by(map.executed_in(executed))
      described = ancestors | map.files_reached_by(Observed.described)
      { 'coverage' => coverage,
        'opened' => coverage | map.files_reached_by(map.opened_in(executed.keys)),
        'ancestors' => ancestors, 'described' => described,
        'instantiated' => described | map.files_reached_by(Observed.instantiated_classes) }
    end
  end

  # Replaces loaded-set attribution with the definition map. A loaded file that no
  # example reached stays an input of every example.
  module Candidate
    def attribute_to_example(example_id, inputs)
      map = Observed.definitions
      executed = map.executed_in(@examples_coverage.fetch(example_id))
      files = map.files_reached_by(executed + Observed.described + Observed.instantiated_classes)
      super(example_id, inputs | loaded_inputs.values_at(*files).compact)
    end

    def finalize
      attributed = @graph.example_ids.each_with_object(Set.new) { |id, paths| paths.merge(@graph.paths_for(id)) }
      unreached = loaded_inputs.values.reject { |input| attributed.include?(input.path) }
      @graph.example_ids.each do |id|
        reached = @graph.paths_for(id)
        method(:attribute_to_example).super_method.call(id, unreached)
        @graph.register_example(id, reached | @graph.paths_for(id))
      end
      super
    end

    def loaded_inputs
      @loaded_files_tracker.instance_variable_get(:@input_cache)
    end
  end

  module WithoutLoadedSet
    def loaded_set_inputs = Set.new

    def stop_example(...)
      super
      Set.new
    end
  end
end
