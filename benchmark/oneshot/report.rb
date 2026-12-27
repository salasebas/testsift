# frozen_string_literal: true

module OneShot
  module Report
    LABELS = { 'gitlab' => 'gitlab (TestSift port)' }.freeze

    module_function

    def table(path)
      rows = File.readlines(path).map { |line| JSON.parse(line, symbolize_names: true) }
      groups = rows.group_by { |row| row.values_at(:suite, :mode, :phase) }
      { 'rails' => 'Rails', 'rubocop' => 'RuboCop' }.each do |suite, title|
        puts "### #{title}", ''
        puts '| Mode | Source | Wall s, median [min, max] | Peak MiB | Reads | Read ms | Selected | Missed |'
        puts '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |'
        SUITES.fetch(suite).product(%w[cold changed]).each do |mode, phase|
          samples = groups.fetch([suite, mode, phase]).sort_by { |row| row.fetch(:round) }
          raise 'missing or duplicate rounds' unless samples.map { |row| row.fetch(:round) } == (0..5).to_a

          label = LABELS.fetch(mode, mode)
          puts "| #{label} | #{phase} | #{summary(samples.first, samples.drop(1)).join(' | ')} |"
        end
        puts
      end
    end

    def summary(profile, clean)
      %i[ids failures missed].each do |key|
        raise "unstable #{key}" unless clean.all? { |row| row[key] == profile[key] }
      end

      wall = clean.map { |row| row.fetch(:seconds) }.sort
      rss = clean.map { |row| row.fetch(:peak_rss_kib) }.sort
      reads = profile.fetch(:snapshots).values
      calls = reads.sum { |read| read.fetch(:calls) }
      elapsed = reads.sum { |read| read.fetch(:seconds) }
      time = format('%<median>.3f [%<min>.3f, %<max>.3f]', median: wall[2], min: wall.first, max: wall.last)
      [time, (rss[2] / 1024).round,
       calls, (elapsed * 1000).round, profile.fetch(:ids).size, profile.fetch(:missed, []).size]
    end
  end
end

if $PROGRAM_NAME == __FILE__
  require_relative 'run'
  OneShot::Report.table(File.join(ARGV.fetch(0), 'runs.jsonl'))
end
