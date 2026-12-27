# frozen_string_literal: true

require 'json'

require_relative 'validation'

module OSSBenchmark
  module Report
    CELL_KEYS = %i[project suite case tracer variant].freeze

    module_function

    def percentile(values, fraction)
      sorted = values.compact.sort
      return nil if sorted.empty?

      sorted.fetch((fraction * sorted.size).ceil - 1)
    end

    def summarize(rows, projects, failures)
      measured = rows.select { |row| row[:round].is_a?(Integer) }
      problems = (failures + rows.select { |row| problem?(row) }.map { |row| problem(row) }).uniq
      { valid: problems.empty?, problems: problems,
        cells: measured_cells(measured),
        comparisons: compare(measured), oracles: oracle_summary(projects),
        seeds: projects.transform_values { |state| state.fetch(:seeds) } }
    end

    def oracle_summary(projects)
      projects.transform_values do |state|
        state.fetch(:oracles).transform_values { |oracle| oracle.slice(:total, :failures) }
      end
    end

    def problem?(row)
      !row[:valid] || row[:missed_failures].to_a.any? || row[:status_mismatches].to_a.any?
    end

    def problem(row)
      row.slice(:project, :case, :tracer, :variant, :round, :executed, :total, :skipped, :lost, :errors,
                :missed_failures, :status_mismatches)
    end

    def measured_cells(measured)
      cells = measured.group_by { |row| row.values_at(*CELL_KEYS) }.map { |key, samples| cell(key, samples) }
      cells.group_by { _1.values_at(:project, :suite) }.each_value { |group| compare_times(group) }
      cells
    end

    def cell(key, samples)
      valid = samples.reject { |row| problem?(row) }
      CELL_KEYS.zip(key).to_h.merge(
        samples: samples.size, valid_samples: valid.size,
        p50_seconds: percentile(valid.map { _1[:wall_seconds] }, 0.5),
        p95_seconds: percentile(valid.map { _1[:wall_seconds] }, 0.95),
        p50_peak_rss_kib: percentile(valid.map { _1[:peak_rss_kib] }, 0.5),
        p50_allocations: percentile(valid.map { _1[:allocations] }, 0.5),
        p50_cache_bytes: percentile(valid.map { _1[:cache_bytes] }, 0.5),
        p50_report_bytes: percentile(valid.map { _1[:report_bytes] }, 0.5),
        p50_selection_seconds: percentile(valid.filter_map { _1[:selection_seconds] }, 0.5),
        **selection(samples), **correctness(samples)
      )
    end

    def selection(samples)
      {
        executed: samples.map { _1[:executed] }.minmax, total: samples.map { _1[:total] }.uniq,
        selected_ratio: samples.filter_map { _1[:selected_ratio] }.minmax,
        skipped: samples.map { _1[:skipped] }.minmax, lost: samples.map { _1[:lost] }.minmax
      }
    end

    def compare_times(cells)
      complete = cells.select { _1[:valid_samples] == _1[:samples] }
      baselines = complete.select { _1[:case] == 'plain' }.to_h { |cell| [cell[:variant], cell] }
      complete.each do |cell|
        plain = baselines[cell[:variant]]
        next unless plain && plain[:samples] == cell[:samples] && plain[:p50_seconds].positive?

        cell[:relative_to_plain] = cell[:p50_seconds].fdiv(plain[:p50_seconds])
        cell[:recording_overhead_seconds] = cell[:p50_seconds] - plain[:p50_seconds] if cell[:case] == 'full'
      end
      compare_warm_runs(complete, baselines[nil])
    end

    def compare_warm_runs(complete, baseline)
      complete.select { _1[:case] == 'warm' && _1[:relative_to_plain] }.each do |warm|
        full = complete.find { _1[:case] == 'full' && _1[:tracer] == warm[:tracer] }
        next unless full && full[:recording_overhead_seconds]

        saving = baseline[:p50_seconds] - warm[:p50_seconds]
        warm[:break_even_runs] = break_even(full[:recording_overhead_seconds], saving)
      end
    end

    def break_even(overhead, saving)
      return 0 unless overhead.positive?
      return 'never' unless saving.positive?

      overhead.fdiv(saving).ceil
    end

    def correctness(samples)
      failures = samples.sum { _1[:oracle_failures] }
      detected = samples.sum { _1[:detected_failures] }
      { oracle_failures: failures, detected_failures: detected,
        failure_recall: failures.positive? ? detected.fdiv(failures) : nil,
        missed_failures: samples.sum { _1[:missed_failures].to_a.size },
        status_mismatches: samples.sum { _1[:status_mismatches].to_a.size },
        errors: samples.flat_map { _1[:errors] }.uniq }
    end

    def compare(rows)
      traced = rows.select { |row| row[:tracer] && !problem?(row) }
      traced.group_by { |row| row.values_at(:project, :case, :variant) }.map do |(project, kase, variant), samples|
        sets = selections(samples)
        { project: project, case: kase, variant: variant,
          selected: sets.transform_values { |list| list.map(&:size) },
          deterministic: sets.transform_values(&:one?), **agreement(sets) }
      end
    end

    def selections(samples)
      samples.group_by { |row| row[:tracer] }.transform_values do |list|
        list.map { |row| Validation.executed_ids(row) }.uniq
      end
    end

    def agreement(sets)
      return {} unless sets.size == 2 && sets.values.all?(&:one?)

      first, second = sets.keys
      a = sets.fetch(first).first
      b = sets.fetch(second).first
      { identical: a == b, only_counts: { first => (a - b).size, second => (b - a).size },
        only: { first => (a - b).sort.first(20), second => (b - a).sort.first(20) } }
    end

    def markdown(summary, metadata)
      lines = ["# OSS benchmark #{metadata[:recorded_at]}", '',
               "Host: #{metadata[:cpu]}, #{metadata[:memory]}, #{metadata[:kernel]}. Docker #{metadata[:docker]}.",
               "Tracers requested: #{tracer_versions(metadata)}.", '']
      summary[:cells].group_by { _1[:project] }.each do |project, cells|
        lines.concat(project_section(project, cells, metadata.dig(:projects, project)))
        lines.concat(comparison_section(summary[:comparisons].select { _1[:project] == project }))
      end
      lines.concat(problem_section(summary[:problems]))
      "#{lines.join("\n")}\n"
    end

    def tracer_versions(metadata)
      metadata.fetch(:options).fetch(:tracers).map do |name|
        version = name == 'testsift' ? metadata.fetch(:testsift) : metadata.fetch(:rspec_tracer)
        "#{name} #{version.values_at(:version, :revision).compact.join(' ')}"
      end.join(', ')
    end

    def project_section(project, cells, info)
      lines = ["## #{project}", '']
      if info
        lines << "#{info[:repository]} `#{info[:tag]}` (`#{info[:commit]}`), #{info[:ruby]}, " \
                 "suite `#{info[:suite]}`, runner `#{info.dig(:runner, 'name')}`, " \
                 "#{info[:expected_processes]} RSpec process(es)." << ''
      end
      lines << '| Case | Tracer | Variant | Valid/n | p50 s | p95 s | vs RSpec | Recording s | ' \
               'Selection ms | Break-even |'
      lines << '|---|---|---|---|---|---|---|---|---|---|'
      ordered = cells.sort_by { [_1[:tracer].to_s, _1[:case], _1[:variant].to_s] }
      ordered.each { |cell| lines << timing_row(cell) }
      lines << '' << '| Case | Tracer | Variant | Executed | Skipped | Lost | Oracle | Missed failures | Recall |'
      lines << '|---|---|---|---|---|---|---|---|---|'
      ordered.each { |cell| lines << correctness_row(cell) }
      lines << ''
    end

    def label(cell)
      "| #{cell[:case]} | #{cell[:tracer] || '-'} | #{cell[:variant] || '-'} |"
    end

    def timing_row(cell)
      relative = cell[:relative_to_plain] ? format('%.2fx', cell[:relative_to_plain]) : 'n/a'
      selection = cell[:p50_selection_seconds] ? format('%.2f', cell[:p50_selection_seconds] * 1000) : 'n/a'
      "#{label(cell)} #{cell[:valid_samples]}/#{cell[:samples]} | #{seconds(cell[:p50_seconds])} | " \
        "#{seconds(cell[:p95_seconds])} | #{relative} | #{seconds(cell[:recording_overhead_seconds])} | " \
        "#{selection} | #{cell.fetch(:break_even_runs, 'n/a')} |"
    end

    def correctness_row(cell)
      recall = cell[:failure_recall] ? format('%.1f%%', 100 * cell[:failure_recall]) : 'n/a'
      counts = cell.values_at(:executed, :skipped, :lost, :total).map { _1.uniq.join('-') }
      "#{label(cell)} #{counts.join(' | ')} | #{cell[:missed_failures]} | #{recall} |"
    end

    def comparison_section(entries)
      entries = entries.select { _1.key?(:identical) }
      return [] if entries.empty?

      lines = ['| Case | Change | Selected per tracer | Identical |', '|---|---|---|---|']
      entries.each do |entry|
        counts = entry[:selected].map { |tracer, sizes| "#{tracer} #{sizes.join('/')}" }.join(', ')
        detail = if entry[:identical]
                   'yes'
                 else
                   "no (only #{entry[:only_counts].map do |tracer, count|
                     "#{tracer} #{count}"
                   end.join(', ')})"
                 end
        lines << "| #{entry[:case]} | #{entry[:variant] || '-'} | #{counts} | #{detail} |"
      end
      lines << ''
    end

    def problem_section(problems)
      return [] if problems.empty?

      ['## Problems', '', *problems.map { "- `#{JSON.generate(_1)[0, 600]}`" }, '']
    end

    def seconds(value)
      value ? format('%.3f', value) : 'n/a'
    end
  end
end
