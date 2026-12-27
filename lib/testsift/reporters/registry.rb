# frozen_string_literal: true

require_relative 'base'

module TestSift
  # Internal Reporters — see {TestSift} for the user-facing surface.
  # @api private
  module Reporters
    # Orchestrates reporter emission at finalize-time. Called from
    # `TestSift#run_exit_tasks` once the Engine has persisted its
    # Snapshot (architectural decision (a): wire from run_exit_tasks,
    # not Engine-internal). Each configured reporter gets an isolated
    # rescue; a buggy reporter warns + continues, never propagates a
    # non-zero exit into the user's test suite.
    #
    # Reporter resolution:
    #   - Configuration#reporters returns `[[name_or_class, opts], ...]`
    #     when the user called `add_reporter`; `nil` otherwise.
    #   - When nil, falls back to `DEFAULTS` (`[:terminal, :json]`).
    #   - Symbol names resolve via `BUILT_INS` to in-tree reporter
    #     classes. Class values pass through as-is (custom reporters
    #     conforming to `Reporters::Base`).
    #   - Unknown symbols raise `ArgumentError` at emit time; the DSL
    #     validates eagerly, so this is the safety net for programmatic
    #     callers.
    class Registry
      # Symbol -> lazy class-name mapping. Strings (not Class constants)
      # so the require order doesn't force load of reporter classes
      # when the Registry module itself is loaded - matches how
      # `storage_backend`'s Configuration DSL defers backend resolution.
      BUILT_INS = {
        terminal: 'TestSift::Reporters::TerminalReporter',
        json: 'TestSift::Reporters::JsonReporter',
        html: 'TestSift::Reporters::HtmlReporter'
      }.freeze

      # Internal constant.
      # @api private
      DEFAULTS = %i[terminal json html].freeze

      # Internal helper for the tracer pipeline.
      # @api private
      def self.emit_all(configuration:, snapshot:, report_dir:, run_metadata:)
        new(configuration: configuration).emit_all(
          snapshot: snapshot, report_dir: report_dir, run_metadata: run_metadata
        )
      end

      # Internal method on the tracer pipeline.
      # @api private
      def initialize(configuration:)
        @configuration = configuration
      end

      # Internal method on the tracer pipeline.
      # @api private
      def emit_all(snapshot:, report_dir:, run_metadata:)
        entries = resolve_entries
        return [] if entries.empty?
        return [] if Base.empty_snapshot?(snapshot)

        warn_duplicates(snapshot.duplicate_examples)

        entries.map { |klass, opts| emit_one(klass, opts, snapshot, report_dir, run_metadata) }
      end

      def warn_duplicates(duplicates)
        return if duplicates.empty?
        return unless @configuration.fail_on_duplicates

        total = duplicates.sum { |_, entries| entries.count }
        logger.warn(
          "TestSift detected #{total} duplicate example(s) across " \
          "#{duplicates.size} identity hash(es). TestSift never skips these examples. " \
          "Give them distinct descriptions to cache them separately.\n#{duplicate_report(duplicates)}"
        )
      end

      private

      def duplicate_report(duplicates)
        duplicates.map do |example_id, entries|
          labelled = entries.map { |entry| "    - #{example_label(entry)}" }
          "  #{example_id}\n#{labelled.join("\n")}"
        end.join("\n")
      end

      def example_label(entry)
        file = entry[:rerun_file_name] || entry[:file_name]
        line = entry[:rerun_line_number] || entry[:line_number]

        "#{file}:#{line} #{entry[:full_description] || entry[:description]}".rstrip
      end

      # Internal method on the tracer pipeline.
      # @api private
      def resolve_entries
        declared = @configuration.respond_to?(:reporters) ? @configuration.reporters : nil
        source = declared && !declared.empty? ? declared : DEFAULTS.map { |name| [name, {}] }
        source.map { |name_or_class, opts| [resolve_class(name_or_class), opts || {}] }
      end

      # Internal method on the tracer pipeline.
      # @api private
      def resolve_class(name_or_class)
        return name_or_class if name_or_class.is_a?(Class)

        const_name = BUILT_INS.fetch(name_or_class) do
          raise ArgumentError, "unknown reporter: #{name_or_class.inspect}"
        end

        Object.const_get(const_name)
      end

      # Internal method on the tracer pipeline.
      # @api private
      def emit_one(klass, opts, snapshot, report_dir, run_metadata)
        reporter = klass.new(
          snapshot: snapshot,
          report_dir: report_dir,
          run_metadata: run_metadata,
          logger: logger,
          **opts
        )
        reporter.generate
      rescue StandardError => e
        warn_continue(klass, e)
        nil
      end

      # Internal method on the tracer pipeline.
      # @api private
      def warn_continue(klass, err)
        logger&.warn("testsift: reporter #{klass.name} failed (#{err.class}: #{err.message})")
      end

      # Internal method on the tracer pipeline.
      # @api private
      def logger
        @configuration.respond_to?(:logger) ? @configuration.logger : nil
      end
    end
  end
end
