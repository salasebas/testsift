# frozen_string_literal: true

require 'prism'

module DefinitionMap
  # One source edit. Line numbers stay fixed so the edit changes behavior only.
  Mutant = Struct.new(:path, :kind, :line, :from, :bytes, :text) do
    def apply(source)
      binary = source.b
      binary[0, from] + text.b + binary[(from + bytes)..]
    end
  end

  class MutantFinder < Prism::Visitor
    VISIBILITY = %i[private public protected private_class_method public_class_method private_constant
                    module_function require require_relative require_dependency].freeze
    NESTED_BODIES = %i[included prepended class_methods with_options].freeze

    CODE = [Prism::BlockNode, Prism::LambdaNode, Prism::DefNode].freeze
    HEREDOC = /<<[~-]?["'`]?[A-Z]/

    attr_reader :mutants

    def self.scan(root, path)
      result = Prism.parse_file(File.join(root, path))
      finder = new(path)
      result.value.accept(finder) if result.success?
      finder
    end

    # Whether the file assigns constants and has no methods, blocks, or class-body calls.
    def self.constants_only?(root, path)
      leaves = leaves(Prism.parse_file(File.join(root, path)).value.statements)
      leaves.grep(Prism::ConstantWriteNode).any? && leaves.all? { |node| inert?(node) }
    end

    def self.leaves(node)
      case node
      when Prism::StatementsNode then node.body.flat_map { leaves(_1) }
      when Prism::ClassNode, Prism::ModuleNode then node.body ? leaves(node.body) : []
      else [node]
      end
    end

    def self.inert?(node)
      allowed = case node
                when Prism::ConstantWriteNode then true
                when Prism::CallNode then node.receiver.nil? && VISIBILITY.include?(node.name)
                end
      allowed && node.breadth_first_search { |child| CODE.include?(child.class) }.nil?
    end
    private_class_method :leaves, :inert?

    def initialize(path)
      super()
      @path = path
      @mutants = []
    end

    def visit_def_node(node)
      add(:method, node.body, 'nil') if node.body.is_a?(Prism::StatementsNode)
    end

    def visit_class_node(node)
      body_calls(node.body)
      super
    end
    alias visit_module_node visit_class_node

    def visit_constant_write_node(node)
      value = node.value
      value = value.receiver if value.is_a?(Prism::CallNode) && value.name == :freeze && value.receiver
      text = changed_literal(value)
      add(:constant, value, text) if text
      super
    end

    private

    def body_calls(body)
      return unless body.is_a?(Prism::StatementsNode)

      body.body.grep(Prism::CallNode).each do |call|
        if NESTED_BODIES.include?(call.name) && call.block.is_a?(Prism::BlockNode)
          body_calls(call.block.body)
        elsif declaration?(call)
          add(:class_body, call, 'nil')
        end
      end
    end

    def declaration?(call)
      return false if call.receiver || call.arguments.nil? || VISIBILITY.include?(call.name)

      call.arguments.arguments.grep(Prism::DefNode).empty?
    end

    def add(kind, node, text)
      location = node.location
      return if location.slice.match?(HEREDOC)

      padding = "\n" * (location.slice.count("\n") - text.count("\n"))
      @mutants << Mutant.new(@path, kind, location.start_line, location.start_offset, location.length, text + padding)
    end

    def changed_literal(node)
      source = node.slice
      case node
      when Prism::StringNode then source.sub(/(?=.\z)/m, 'X') if node.opening && !node.heredoc?
      when Prism::IntegerNode then "(#{source} + 1)"
      when Prism::RegularExpressionNode then '/(?!)/'
      when Prism::ArrayNode then "#{source}.drop(1)" if node.elements.any?
      when Prism::HashNode then "#{source}.drop(1).to_h" if node.elements.any?
      end
    end
  end
end
