# frozen_string_literal: true

require 'bundler'
require 'etc'
require 'tmpdir'
require 'yaml'

require_relative 'checkout'
require_relative 'report'

module DefinitionMap
  # Real selection on the fixture app. Plain RSpec must fail exactly the examples
  # faults.yml names, and the shipped selector must rerun all of them.
  class Check
    APP = File.join(ROOT, 'benchmark/fixtures/definitions_app')
    FAULTS = YAML.safe_load_file(File.join(APP, 'faults.yml'))
    GEMFILE = File.join(ROOT, 'spec/fixtures/rails_app/Gemfile')
    SELECTORS = %w[current candidate].freeze
    # Scored from a recording, because TestSift has no such selector.
    SCORED = 'coverage-or-all'
    LOADING = { 'lazy' => '0', 'eager' => '1' }.freeze

    def run
      Dir.mktmpdir do |directory|
        @directory = directory
        prime
        rows = LOADING.keys.product(FAULTS.keys)
        results = parallel(rows) { |loading, fault| judge(loading, fault) }
        report(results)
        results.all? { |row| row['missed']['current'].empty? && row['wrong'].zero? }
      end
    end

    private

    def prime
      @source = checkout('source', '0')
      ids = @source.run(result('names'), mode: 'none')
      raise File.read(File.join(result('names'), 'output.log')) unless ids[:complete] && ids[:failed].empty?

      @names = descriptions
      parallel(LOADING.keys.product(SELECTORS)) do |loading, selector|
        app = checkout("#{loading}-#{selector}", LOADING.fetch(loading))
        row = app.run(result("prime-#{loading}-#{selector}"), mode: selector)
        raise "#{loading} #{selector} did not record every example" unless row[:executed].size == @names.size
      end
      @recordings = parallel(LOADING.to_a) { |loading, eager| [loading, recording(loading, eager)] }.to_h
    end

    def recording(loading, eager)
      checkout("#{loading}-record", eager).run(File.join(result(loading), 'record'), mode: 'record')
      Report.new(result(loading))
    end

    def judge(loading, fault)
      edit = FAULTS.fetch(fault)
      oracle = edited_run(loading, edit, "#{loading}-#{fault}-oracle")
      verify(oracle, edit, "#{loading} #{fault}")
      runs = SELECTORS.to_h do |selector|
        [selector, edited_run(loading, edit, "#{loading}-#{fault}-#{selector}", selector: selector)]
      end
      { 'loading' => loading, 'fault' => fault, 'broken' => oracle[:failed].size,
        'ran' => runs.transform_values { |run| run[:executed].size },
        'wrong' => runs.count { |_, run| run[:failed].sort != (oracle[:failed] & run[:executed]).sort },
        'missed' => runs.transform_values { |run| names(oracle[:failed] - run[:executed]) }
          .merge(SCORED => names(oracle[:failed] - @recordings.fetch(loading).selected(SCORED, edit.fetch('path')))) }
    end

    def names(ids) = ids.map { @names.fetch(_1) }

    def edited_run(loading, edit, name, selector: nil)
      app = checkout(name, LOADING.fetch(loading), from: selector && "#{loading}-#{selector}")
      app.edit(edit.fetch('path')) { |source| replace(source, edit) }
      row = app.run(result(name), mode: selector || 'none')
      raise "#{name} did not finish" unless row[:complete]

      row
    end

    def verify(oracle, edit, name)
      failed = names(oracle[:failed]).sort
      expected = edit.fetch('breaks').sort
      raise "#{name} broke #{failed}, expected #{expected}" unless failed == expected
    end

    def replace(source, edit)
      raise "#{edit['from']} must appear once" unless source.scan(edit.fetch('from')).size == 1

      source.sub(edit.fetch('from')) { edit.fetch('to') }
    end

    def descriptions
      file = File.join(@directory, 'names.json')
      env = environment('0')
      system(env, 'bundle', 'exec', 'rspec', '--dry-run', '-f', 'json', '-o', file,
             chdir: @source.path, unsetenv_others: true, exception: true)
      JSON.load_file(file).fetch('examples').to_h { _1.values_at('id', 'description') }
    end

    def checkout(name, eager, from: nil)
      path = File.join(@directory, 'apps', name)
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.cp_r(from ? File.join(@directory, 'apps', from) : APP, path)
      Checkout.new(path, env: environment(eager), command: %w[bundle exec rspec])
    end

    def environment(eager)
      Bundler.unbundled_env.merge('BUNDLE_GEMFILE' => GEMFILE, 'BUNDLE_FROZEN' => '1', 'EAGER_LOAD' => eager)
    end

    def result(name) = File.join(@directory, 'results', name)

    def parallel(items)
      items.each_slice([Etc.nprocessors / 2, 1].max).flat_map do |slice|
        slice.map { |item| Thread.new { yield(*item) } }.map(&:value)
      end
    end

    def report(results)
      puts "#{@names.size} examples. Every edit breaks exactly the examples named in faults.yml."
      puts '| Loading | Edit | Broken | Current ran | Current missed | Candidate ran | Candidate missed | ' \
           'Coverage-or-all missed |'
      puts '| --- | --- | ---: | ---: | --- | ---: | --- | --- |'
      results.each do |row|
        cells = SELECTORS.flat_map { |name| [row['ran'][name], row['missed'][name].join(', ')] }
        cells << row['missed'][SCORED].join(', ')
        puts "| #{[row['loading'], row['fault'], row['broken'], *cells].join(' | ')} |"
      end
    end
  end
end

exit(DefinitionMap::Check.new.run ? 0 : 1) if $PROGRAM_NAME == __FILE__
