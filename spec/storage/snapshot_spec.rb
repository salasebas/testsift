# frozen_string_literal: true

require 'set'
require 'testsift/storage/snapshot'

RSpec.describe TestSift::Storage::Snapshot do
  describe '.empty' do
    subject(:snapshot) { described_class.empty(schema_version: 3, run_id: 'run-abc') }

    it 'stamps the schema_version' do
      expect(snapshot.schema_version).to eq(3)
    end

    it 'stamps the run_id' do
      expect(snapshot.run_id).to eq('run-abc')
    end

    it 'defaults Hash-shaped fields to empty Hash' do
      %i[
        all_examples duplicate_examples all_files dependency reverse_dependency
        examples_coverage boot_set wsi_snapshot env_snapshot env_dependency
      ].each { |field| expect(snapshot.send(field)).to eq({}) }
    end

    it 'defaults example-id collections to empty Set' do
      %i[interrupted_examples flaky_examples failed_examples pending_examples skipped_examples]
        .each { |field| expect(snapshot.send(field)).to eq(Set.new) }
    end

    it 'defaults boot_set to an empty Hash (schema_version 3 field)' do
      expect(snapshot.boot_set).to eq({})
    end

    it 'defaults wsi_snapshot to an empty Hash' do
      expect(snapshot.wsi_snapshot).to eq({})
    end

    it 'defaults env_snapshot to an empty Hash' do
      expect(snapshot.env_snapshot).to eq({})
    end

    it 'defaults env_dependency to an empty Hash' do
      expect(snapshot.env_dependency).to eq({})
    end
  end

  describe '.merge_examples' do
    let(:first) { { rspec_id: 'a' } }
    let(:second) { { rspec_id: 'b' } }

    it 'combines a local collision with a singleton from another worker' do
      a = described_class.new(duplicate_examples: { 'shared' => [first, second] })
      b = described_class.new(all_examples: { 'shared' => { rspec_id: 'c' } })
      _, duplicates = described_class.merge_examples([a, b])
      expect(duplicates).to eq('shared' => [{ rspec_id: 'c' }, first, second])
    end

    it 'counts every discovery when the same RSpec example loads on different workers' do
      a = described_class.new(all_examples: { 'shared' => first, 'unique' => second })
      b = described_class.new(all_examples: { 'shared' => first })
      examples, duplicates = described_class.merge_examples([a, b])
      expect([examples['unique'], duplicates]).to eq([second, { 'shared' => [first, first] }])
    end

    it 'ignores stored metadata without an RSpec discovery when counting collisions' do
      stale = described_class.new(all_examples: { 'old' => {}, 'new' => first })
      current = described_class.new(all_examples: { 'old' => first, 'new' => {} })
      _, duplicates = described_class.merge_examples([stale, current])
      expect(duplicates).to be_empty
    end
  end

  describe '.from_run' do
    let(:fields) do
      described_class.empty(schema_version: 3, run_id: nil).to_h.merge(
        all_examples: { 'dup' => {}, 'unique' => {} },
        duplicate_examples: { 'dup' => [{ execution_result: {} }, { run_reason: 'No cache' }] },
        dependency: { 'dup' => Set['shared', 'old'], 'unique' => Set['shared'] },
        reverse_dependency: { 'shared' => Set['dup', 'unique'], 'old' => Set['dup'] },
        filtered_examples: { 'dup' => 'Failed previously', 'unique' => 'Files changed' }
      )
    end

    it 'retains only unique examples in both directions of the dependency graph' do
      snapshot = described_class.from_run(**fields)
      expect([snapshot.dependency, snapshot.reverse_dependency]).to eq(
        [{ 'unique' => Set['shared'] }, { 'shared' => Set['unique'] }]
      )
    end

    it 'derives the run ID only from cacheable identities' do
      expect(described_class.from_run(**fields).run_id).to eq(Digest::MD5.hexdigest('["unique"]'))
    end

    it 'tallies reasons after discarding the stale reason for a duplicate' do
      expect(described_class.from_run(**fields).cache_hit_reason).to eq('Files changed' => 1)
    end

    it 'keeps both duplicate entries out of the cacheable example list' do
      snapshot = described_class.from_run(**fields)
      expect([snapshot.all_examples.keys, snapshot.duplicate_examples]).to eq([['unique'], { 'dup' => [{}, {}] }])
    end

    %i[interrupted_examples flaky_examples failed_examples pending_examples skipped_examples
       examples_coverage env_dependency].each do |field|
      it "removes stale #{field} for an identity that now collides" do
        stale = fields.fetch(field).is_a?(Set) ? Set['dup'] : { 'dup' => {} }
        expect(described_class.from_run(**fields, field => stale)[field]).to be_empty
      end
    end
  end

  describe 'value semantics' do
    it 'compares equal when every field matches' do
      a = described_class.empty(schema_version: 3, run_id: 'x')
      b = described_class.empty(schema_version: 3, run_id: 'x')

      expect(a).to eq(b)
    end

    it 'differs when run_id differs' do
      a = described_class.empty(schema_version: 3, run_id: 'x')
      b = described_class.empty(schema_version: 3, run_id: 'y')

      expect(a).not_to eq(b)
    end

    it 'differs when boot_set differs' do
      a = described_class.empty(schema_version: 3, run_id: 'x')
      b = described_class.empty(schema_version: 3, run_id: 'x')
      b.boot_set = { 'lib/a.rb' => 'deadbeef' }

      expect(a).not_to eq(b)
    end

    it 'differs when env_snapshot differs' do
      a = described_class.empty(schema_version: 3, run_id: 'x')
      b = described_class.empty(schema_version: 3, run_id: 'x')
      b.env_snapshot = { 'API_KEY' => 'facade1' }

      expect(a).not_to eq(b)
    end

    it 'differs when env_dependency differs' do
      a = described_class.empty(schema_version: 3, run_id: 'x')
      b = described_class.empty(schema_version: 3, run_id: 'x')
      b.env_dependency = { 'ex1' => ['API_KEY'] }

      expect(a).not_to eq(b)
    end
  end
end
