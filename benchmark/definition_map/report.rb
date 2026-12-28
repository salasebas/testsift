# frozen_string_literal: true

require 'json'
require 'set'

require_relative 'collector'

module DefinitionMap
  class Report
    PHASES = %w[wall_seconds boot_seconds examples_seconds].freeze
    # These run every example when their base policy selects none.
    OR_ALL = { 'coverage-or-all' => 'coverage', 'fallback' => 'instantiated' }.freeze
    REPLAY = %w[name mode total selected failed].freeze

    def self.median(values)
      sorted = values.sort
      (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0
    end

    def initialize(output)
      @output = output
      record = JSON.load_file(File.join(output, 'record', 'record.json'))
      @paths = record.fetch('paths')
      @boot = names(record.fetch('boot')).to_set
      @loaded = names(record.fetch('loaded'))
      @inputs = record.fetch('examples')
      @index = @paths.each_with_index.to_h
    end

    def print
      puts [files, mutants, replay, timing].compact.join("\n\n")
    end

    # Examples a policy would run after an edit to path.
    def selected(policy, path)
      id = @index[path]
      base = OR_ALL.fetch(policy, policy)
      hits = (@selected ||= {})[[base, path]] ||=
        @inputs.filter_map { |name, sets| name if sets.fetch(base).include?(id) }
      OR_ALL.key?(policy) && hits.empty? ? @inputs.keys : hits
    end

    # TestSift reruns examples with duplicate identities every time, so they have no recorded inputs to judge.
    def mutant_rows
      rows('mutants.jsonl').reject { unusable?(_1) }.map { |row| row.merge('failed' => row['failed'] & @inputs.keys) }
    end

    private

    def names(ids) = ids.map { @paths[_1] }

    def rows(name)
      path = File.join(@output, name)
      File.exist?(path) ? File.readlines(path).map { JSON.parse(_1) } : []
    end

    def files
      constants = JSON.load_file(File.join(@output, 'constants_only.json'))
      app = @loaded.reject { _1.end_with?('_spec.rb') }
      executed, idle = app.partition { selected('coverage', _1).any? }
      unreached = idle.reject { selected('instantiated', _1).any? }
      table(%w[Files Count Constants-only Loaded-before-first-example],
            { 'loaded, without spec files' => app, 'some example ran a line' => executed,
              'no example ran a line' => idle, 'no signal reached' => unreached }
              .map { |name, list| [name, list.size, (list & constants).size, list.count { @boot.include?(_1) }] })
    end

    def mutants
      all = rows('mutants.jsonl')
      return if all.empty?

      usable = mutant_rows
      groups = usable.group_by { |row| "#{row['kind']}, #{row['executed'] ? 'executed' : 'idle'} file" }.sort.to_h
      body = groups.merge('all' => usable).flat_map do |name, list|
        POLICIES.map { |policy| [name, list.size, policy, *score(policy, list)] }
      end
      ["#{all.size} edits, #{usable.size} usable, #{usable.count { _1['failed'].any? }} broke a tracked example, " \
       "#{all.count { _1['unstable'] }} unstable, #{@inputs.size} tracked examples",
       table(%w[Edit Usable Policy Breaking Undetected Partly-missed Missed-failures All-failures Extra-examples
                Selected,-breaking Selected,-usable], body)].join("\n\n")
    end

    def unusable?(row) = !row['complete'] || row['missing'].positive?

    # An edit is undetected when the policy runs none of the examples it broke.
    def score(policy, list)
      breaking = list.select { _1['failed'].any? }
      results = breaking.map { |row| [row['failed'], selected(policy, row['path'])] }
      undetected, detected = results.partition { |failed, run| !failed.intersect?(run) }
      [breaking.size, undetected.size, detected.count { |failed, run| (failed - run).any? },
       results.sum { |failed, run| (failed - run).size }, results.sum { |failed, _| failed.size },
       results.sum { |failed, run| (run - failed).size }, mean_selected(policy, breaking), mean_selected(policy, list)]
    end

    def mean_selected(policy, list)
      return '-' if list.empty?

      ratio = list.sum { |row| selected(policy, row['path']).size.fdiv(@inputs.size) } / list.size
      format('%.1f%%', ratio * 100)
    end

    def replay
      all = rows('replay.jsonl')
      return if all.empty?

      table(%w[Edit Selector Examples Selected Failures Missed Valid],
            all.map { |row| [*row.values_at(*REPLAY), row['missed'].size, row['complete']] })
    end

    def timing
      all = rows('timing.jsonl')
      return if all.empty?

      plain = all.select { _1['name'] == 'coverage' }.to_h { _1.values_at('round', 'examples_seconds') }
      body = all.group_by { _1['name'] }.map do |name, list|
        ratios = list.map { |row| row['examples_seconds'] / plain.fetch(row['round']) }
        [name, list.size, *PHASES.map { |key| range(list.map { |row| row[key] }) }, range(ratios), list.first['events']]
      end
      table(%w[Mode Runs Wall-s Boot-s Examples-s Examples-vs-coverage-in-same-round Events], body)
    end

    def range(values)
      format('%<median>.3f [%<min>.3f, %<max>.3f]', median: self.class.median(values), min: values.min, max: values.max)
    end

    def table(header, body)
      [header.map { _1.tr('-', ' ') }, header.map { '---' }, *body].map { "| #{_1.join(' | ')} |" }.join("\n")
    end
  end
end

DefinitionMap::Report.new(File.expand_path(ARGV.fetch(0))).print if $PROGRAM_NAME == __FILE__
