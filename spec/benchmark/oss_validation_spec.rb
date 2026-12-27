# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'set'
require 'tmpdir'
require_relative '../../benchmark/oss/validation'
require_relative '../../benchmark/oss/report'

RSpec.describe OSSBenchmark::Validation do
  let(:directory) { Dir.mktmpdir('testsift-oss-validation') }
  let(:oracle_ids) { %w[a b c d] }
  let(:oracle) { { ids: oracle_ids.to_set, failures: [], total: oracle_ids.size } }
  let(:expected) { { source: 'rubygems', version: '0.0.1' } }
  let(:process) do
    { 'pid' => 1, 'exit_status' => 0, 'failures' => 0, 'finished' => true, 'tracer_started' => true,
      'tracer_version' => '0.0.1', 'tracer_path' => '/gems/testsift-0.0.1' }
  end

  after { FileUtils.rm_rf(directory) }

  def row(examples, processes: [process], exit_code: 0, cache_examples: 4, duplicate_examples: 0)
    File.write(File.join(directory, 'examples.json'), JSON.generate(examples))
    { artifact_directory: directory, skipped_ids: [], processes: processes, executed: examples.size,
      unique_executed: examples.map(&:first).uniq.size, exit_code: exit_code,
      failures: examples.select { |_, status| status == 'failed' }.map(&:first),
      cache_examples: cache_examples, duplicate_examples: duplicate_examples }
  end

  def validate(data, kase: 'full', processes: 1, with_oracle: oracle)
    data[:case] = kase
    data[:tracer] = 'testsift'
    described_class.new(data, with_oracle, processes: processes, tracer_version: expected).apply
    data
  end

  def passed(*ids)
    ids.map { |id| [id, 'passed'] }
  end

  it 'accepts a complete traced full run' do
    expect(validate(row(passed('a', 'b', 'c', 'd')))).to include(valid: true, selected_ratio: 1.0, errors: [])
  end

  it 'rejects a run whose worker never reported' do
    data = validate(row(passed('a', 'b', 'c', 'd')), processes: 2)
    expect(data[:errors]).to include('1 RSpec processes reported, expected 2')
  end

  it 'rejects a worker that did not reach its exit hook' do
    data = validate(row(passed('a', 'b', 'c', 'd'), processes: [process.merge('finished' => nil)]))
    expect(data[:errors]).to include('an RSpec process did not finish')
  end

  it 'rejects an unsuccessful worker even when the parent succeeded' do
    workers = [process, process.merge('pid' => 2, 'exit_status' => 2)]
    data = row(passed('a', 'b', 'c', 'd'), processes: workers)
    expect(validate(data, processes: 2)[:errors]).to include('pid 2 exit 2 with 0 failures')
  end

  it 'rejects a worker with both a failing example and a suite error' do
    worker = process.merge('non_example_failure' => true, 'exit_status' => 1, 'failures' => 1)
    data = row(passed('a', 'b', 'c') + [%w[d failed]], processes: [worker], exit_code: 1)
    result = validate(data, with_oracle: oracle.merge(failures: %w[d]))
    expect(result[:errors]).to include('pid 1 failed outside examples')
  end

  it 'accepts a failing worker when its own example and the oracle failed' do
    workers = [process, process.merge('pid' => 2, 'exit_status' => 1, 'failures' => 1)]
    data = row(passed('a', 'b', 'c') + [%w[d failed]], processes: workers, exit_code: 1)
    result = validate(data, processes: 2, with_oracle: oracle.merge(failures: %w[d]))
    expect(result).to include(valid: true, detected_failures: 1)
  end

  it 'rejects exit 1 in the wrong worker even when the parent correctly exits 1' do
    workers = [process.merge('failures' => 1), process.merge('pid' => 2, 'exit_status' => 1)]
    data = row(passed('a', 'b', 'c') + [%w[d failed]], processes: workers, exit_code: 1)
    result = validate(data, processes: 2, with_oracle: oracle.merge(failures: %w[d]))
    expect(result[:errors]).to contain_exactly('pid 1 exit 0 with 1 failures', 'pid 2 exit 1 with 0 failures')
  end

  it 'rejects an example executed by two workers' do
    data = validate(row(passed('a', 'b', 'c', 'd', 'a'), cache_examples: 4))
    expect(data[:errors]).to include('an example ran in more than one process')
  end

  it 'rejects a traced run whose tracer did not start or loaded another version' do
    broken = process.merge('tracer_started' => nil, 'tracer_version' => '2.0.0.rc.1')
    data = validate(row(passed('a', 'b', 'c', 'd'), processes: [broken]))
    expect(data[:errors]).to include('testsift did not start in pid 1',
                                     'testsift loaded 2.0.0.rc.1 from /gems/testsift-0.0.1')
  end

  it 'reads non-ASCII example IDs when the locale is C' do
    previous = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII
    expect(described_class.executed_ids(row(passed('é')))).to eq(Set['é'])
  ensure
    Encoding.default_external = previous
  end

  it 'rejects a run during which the host slept' do
    data = validate(row(passed('a', 'b', 'c', 'd')).merge(slept_seconds: 8634.2))
    expect(data[:errors]).to include('host slept 8634.2 s during the run')
  end

  it 'rejects a nonzero exit without failing examples' do
    data = validate(row(passed('a', 'b', 'c', 'd'), exit_code: 1))
    expect(data[:errors]).to include('exit 1 with 0 failing examples')
  end

  it 'rejects a full run that skipped examples the tracer did not report as duplicates' do
    data = validate(row(passed('a', 'b', 'c'), cache_examples: 4))
    expect(data[:errors]).to include('1 oracle examples lost (0 duplicates)')
  end

  it 'accounts for examples the tracer reports as duplicate identities' do
    data = validate(row(passed('a', 'b'), cache_examples: 2, duplicate_examples: 2))
    expect(data).to include(valid: false, executed: 2, skipped: 0, lost: 2)
  end

  it 'requires cache entries only for examples outside the executed duplicate set' do
    data = row(passed(*oracle_ids), cache_examples: 2, duplicate_examples: 2).merge(duplicate_ids: %w[b c])
    expect(validate(data)).to include(valid: true, stale_cache_examples: 0)
  end

  it 'rejects a missing cache entry even if the report names an excluded sibling' do
    data = row(passed(*oracle_ids), cache_examples: 2, duplicate_examples: 2).merge(duplicate_ids: %w[b excluded])
    expect(validate(data)[:errors]).to include('cache holds 2 examples, expected at least 3')
  end

  it 'separates confirmed skips from losses on a changed tree' do
    data = row(passed('a')).merge(skipped_ids: %w[b d])
    expect(validate(data, kase: 'changed')).to include(valid: false, executed: 1, skipped: 2, lost: 1)
  end

  it 'accepts a warm run that deliberately skipped every example' do
    expect(validate(row([]).merge(skipped_ids: oracle_ids), kase: 'warm')).to include(valid: true, skipped: 4, lost: 0)
  end

  it 'rejects a cache whose stale entries hide a missing current identity' do
    data = row(passed('a', 'b', 'c', 'd')).merge(missing_cache_examples: 1)
    expect(validate(data)[:errors]).to include('cache lacks 1 current identities')
  end

  it 'rejects an incomplete persisted cache' do
    data = validate(row(passed('a', 'b', 'c', 'd'), cache_examples: 1))
    expect(data[:errors]).to include('cache holds 1 examples, expected at least 4')
  end

  it 'accepts a cache that still holds identities a change removed' do
    expect(validate(row(passed('a', 'b', 'c', 'd'),
                        cache_examples: 6))).to include(valid: true, stale_cache_examples: 2)
  end

  it 'rejects examples the plain oracle never discovered' do
    data = validate(row(passed('a', 'b', 'c', 'd', 'z'), cache_examples: 4))
    expect(data[:errors]).to include('1 examples are absent from the plain oracle')
  end

  it 'records a failure that the oracle saw but the selection omitted' do
    failing = { ids: oracle_ids.to_set, failures: %w[c], total: 4 }
    data = validate(row(passed('a')).merge(skipped_ids: %w[b c d]), kase: 'fault', with_oracle: failing)
    expect(data).to include(valid: false, missed_failures: %w[c], detected_failures: 0, lost: 0)
  end

  it 'records a selected example whose status differs from the oracle' do
    failing = { ids: oracle_ids.to_set, failures: %w[c], total: 4 }
    data = validate(row([%w[c passed]]), kase: 'fault', with_oracle: failing)
    expect(data[:status_mismatches]).to eq(%w[c])
  end
end
