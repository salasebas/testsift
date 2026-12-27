# frozen_string_literal: true

require 'json'
require 'open3'
require 'tempfile'
require 'yaml'

def jobs(workflow)
  YAML.load_file(".github/workflows/#{workflow}.yml").fetch('jobs')
end

def outputs(script, event, *paths)
  Tempfile.create('github-output') do |file|
    env = { 'EVENT' => event, 'GITHUB_EVENT_NAME' => event, 'GITHUB_OUTPUT' => file.path }
    stdout, status = Open3.capture2e(env, 'bash', '-eo', 'pipefail', '-c', script, 'bash', *paths)
    abort stdout unless status.success?
    file.each_line.to_h { |line| line.chomp.split('=', 2) }
  end
end

ci = jobs('ci')
detect = ci.fetch('tier').fetch('steps').find { |step| step['id'] == 'detect' }
tier = <<~BASH
  paths=("$@")
  git() { printf '%s\\n' "${paths[@]}"; }
  #{detect.fetch('run')}
BASH

%w[docs-publish release pr-title].each do |name|
  result = outputs(tier, 'pull_request', ".github/workflows/#{name}.yml", 'README.md')
  abort "#{name} triggered tests" unless result['tier'] == 'lint' && !result.value?('true')
end

%w[
  .github/workflows/ci.yml
  .github/workflows/lint-and-specs.yml
  .github/workflows/full-matrix.yml
  .github/actions/setup/action.yml
].each do |path|
  result = outputs(tier, 'pull_request', path)
  abort "#{path} skipped CI" unless result['tier'] == 'build' && result.fetch('mut_cli') == 'true'
end

mixed = outputs(tier, 'pull_request', '.github/workflows/release.yml', 'lib/testsift/tracker/filter.rb')
abort 'Mixed diff lost tracker coverage' unless mixed['tier'] == 'build' && mixed['mut_tracker'] == 'true'
%w[taskfiles/test-features.yml spec/integration/parallel_tests_spec.rb].each do |path|
  result = outputs(tier, 'pull_request', '.github/workflows/release.yml', path)
  abort "Mixed diff skipped #{path}" unless result['tier'] == 'build'
end

%w[
  fixtures/rails_app/Gemfile
  integration/coverage_json_round_trip_spec.rb
  integration/wide_ar_schema_transactional_spec.rb
  regressions/template_change_invalidates_dependents_spec.rb
].each do |path|
  fixture = outputs(tier, 'pull_request', '.github/workflows/release.yml', "spec/#{path}")
  abort "#{path} skipped Rails" unless fixture['tier'] == 'test' && fixture['run_rails'] == 'true'
end

abort 'Push skipped the matrix' unless outputs(tier, 'push').fetch('tier') == 'build'
abort 'Matrix waits for tests' unless Array(ci.dig('full-matrix', 'needs')) == ['tier']
abort 'CI lost a required check' unless ci.dig('ci-done', 'needs').sort == %w[full-matrix lint-and-specs tier]
gate = ci.fetch('ci-done').fetch('steps').first.fetch('run')
%w[success failure cancelled].repeated_permutation(2) do |lint, matrix|
  env = { 'TIER' => 'build', 'TIER_RESULT' => 'success', 'LINT_RESULT' => lint, 'MATRIX_RESULT' => matrix }
  _, status = Open3.capture2e(env, 'bash', '-e', '-c', gate)
  abort "Wrong CI result for #{lint}, #{matrix}" unless status.success? == (lint == 'success' && matrix == 'success')
end

config = jobs('full-matrix').fetch('matrix-config').fetch('steps').first.fetch('run')
cells = ->(event) { JSON.parse(outputs(config, event).fetch('rails_cells')) }
full = cells.call('push')
pr = cells.call('pull_request')
abort 'Push and dispatch differ' unless full == cells.call('workflow_dispatch')
identities = full.map { |row| row.values_at('ruby', 'rails', 'shard') }
abort 'Expected 26 unique Rails cells' unless identities.size == 26 && identities.uniq == identities
abort 'PR lost Rails canary' unless pr.any? { |row| row.values_at('ruby', 'rails') == %w[3.3 7.1] }
shards, mri = full.partition { |row| !row.fetch('shard').empty? }
abort 'PR lost JRuby shards' unless shards.size == 7 && (shards - pr).empty?
mri.group_by { |row| row.fetch('rails') }.each do |rails, rows|
  bounds = rows.minmax_by { |row| Gem::Version.new(row.fetch('ruby')) }
  abort "PR lost a Rails #{rails} boundary" unless (bounds - pr).empty?
end
abort 'Unexpected PR Rails matrix' unless pr.size == 16 && (pr - full).empty?
