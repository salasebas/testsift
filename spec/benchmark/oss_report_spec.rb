# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'tmpdir'
require_relative '../../benchmark/oss/report'

RSpec.describe OSSBenchmark::Report do
  let(:directory) do
    Dir.mktmpdir('testsift-oss-report').tap do |path|
      File.write(File.join(path, 'examples.json'), '[["a","passed"]]')
    end
  end
  let(:row) do
    { artifact_directory: directory, project: 'p', suite: 'smoke', case: 'fault', tracer: 'testsift',
      variant: 'fault', round: 0, valid: true,
      wall_seconds: 1.0, executed: 1, skipped: 3, lost: 0, total: 4, selected_ratio: 0.25, errors: [],
      oracle_failures: 2, detected_failures: 2, missed_failures: [],
      status_mismatches: [] }
  end

  after { FileUtils.rm_rf(directory) }

  def sample(kase, seconds, variant = nil)
    row.merge(case: kase, variant: variant, tracer: kase == 'plain' ? nil : 'testsift',
              wall_seconds: seconds, oracle_failures: 0, detected_failures: 0)
  end

  it 'keeps missed failures in recall and out of timing percentiles' do
    missed = row.merge(missed_failures: %w[c], detected_failures: 1, wall_seconds: 0.1, round: 1)
    summary = described_class.summarize([row, missed], {}, [])
    expect(summary).to include(valid: false, cells: [include(missed_failures: 1, valid_samples: 1,
                                                             p50_seconds: 1.0, failure_recall: 0.75)])
  end

  it 'matches each change and fault to its own RSpec baseline regardless of order' do
    rows = [sample('plain', 10), sample('plain', 4, 'fault'), row, sample('changed', 6, 'patch'),
            sample('plain', 3, 'patch')]
    cells = described_class.summarize(rows, {}, [])[:cells]
    expect(cells.map { _1[:relative_to_plain] }).to eq([1.0, 1.0, 0.25, 2.0, 1.0])
  end

  it 'never substitutes a base timing for an invalid variant' do
    rows = [sample('plain', 10), sample('plain', 3, 'fault').merge(valid: false), row]
    expect(described_class.summarize(rows, {}, [])[:cells].last).not_to have_key(:relative_to_plain)
  end

  it 'rounds up the warm runs to recover only the extra recording time' do
    rows = [sample('plain', 10), sample('full', 17), sample('warm', 7).merge(selection_seconds: 0.02)]
    cells = described_class.summarize(rows, {}, [])[:cells]
    expect(cells).to match([include(failure_recall: nil), include(recording_overhead_seconds: 7),
                            include(break_even_runs: 3, p50_selection_seconds: 0.02)])
  end

  it 'distinguishes no savings from no cost to recover' do
    expect([described_class.break_even(4, 0), described_class.break_even(0, 3)]).to eq(['never', 0])
  end

  it 'keeps preflight, oracle, and prime rows out of the measured cells' do
    expect(described_class.summarize([row.merge(round: 'prime', missed_failures: [])], {}, [])).to include(
      valid: true, cells: []
    )
  end

  it 'uses nearest-rank percentiles' do
    expect([described_class.percentile([5, 1, 4, 2, 3], 0.5),
            described_class.percentile([5, 1, 4, 2, 3], 0.95)]).to eq([3, 5])
  end
end
