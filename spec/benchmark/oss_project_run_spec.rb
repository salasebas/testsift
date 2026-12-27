# frozen_string_literal: true

require 'spec_helper'
require_relative '../../benchmark/oss/run'

RSpec.describe OSSBenchmark::ProjectRun do
  let(:spec) { YAML.safe_load_file(OSSBenchmark::MANIFEST).fetch('projects').fetch('rubocop') }
  let(:options) { { cases: %w[full warm changed fault], changes: %w[style_for comments_help] } }
  let(:runner) { instance_double(OSSBenchmark::Runner, options: options) }
  let(:workspace) { instance_double(OSSBenchmark::Workspace, spec: spec) }
  let(:cells) { described_class.new(runner, workspace, 'unused').cells(%w[testsift rspec-tracer]) }

  it 'schedules one measured RSpec control per source tree even without an explicit plain case' do
    controls = cells.filter_map { |kase, _, variant| variant || 'base' if kase == 'plain' }
    expect(controls).to contain_exactly('base', 'style_for', 'comments_help', 'fault')
  end

  it 'gives both tracers the same changes as RSpec' do
    variants = cells.select { |kase, _, _| kase == 'changed' }.map { |_, tracer, variant| [tracer, variant] }
    expect(variants).to match_array(%w[testsift rspec-tracer].product(%w[style_for comments_help]))
  end
end
