# frozen_string_literal: true

require_relative 'types'
require_relative 'diagnostics'

module Plod
  module IR
    TYPE_MEMBERS = %i[type ret_type count_type].freeze
    @node_classes = {}

    module Serializable
      def self.included(base)
        base.extend(ClassMethods)
      end

      module ClassMethods
        def from_h(h)
          new(**members.to_h { |name| [name, deserialize_member(name, h[name])] })
        end

        def deserialize_member(name, value)
          case name
          when :loc then Loc.from_h(value)
          when *TYPE_MEMBERS then Types.from_h(value)
          when :values then value.transform_keys(&:to_sym)
          when :objects then value.to_h { |key, type| [key.to_sym, Types.from_h(type)] }
          when :functions then value.to_h { |key, method| [key.to_sym, IR.from_h(method)] }
          when :elsif_list
            (value || []).map { |cond, body| [IR.from_h(cond), (body || []).map { |stmt| IR.from_h(stmt) }] }
          when :args
            if SIGNATURE_CLASSES.any? { |signature| self <= signature }
              (value || []).map { |arg, type| [arg.to_sym, Types.from_h(type)] }
            else
              deserialize_value(value)
            end
          else deserialize_value(value)
          end
        end

        def deserialize_value(value)
          case value
          when Array then value.map { |item| deserialize_value(item) }
          when Hash then value.key?(:kind) ? IR.from_h(value) : value.transform_keys(&:to_sym)
          else value
          end
        end
      end

      def to_h
        members.each_with_object({ kind: kind }) do |name, data|
          value = self[name]
          next if value.nil?

          data[name] = case name
                       when :values then value.transform_keys(&:to_sym)
                       when :objects, :functions then value.transform_keys(&:to_sym).transform_values(&:to_h)
                       else serialize_value(value)
                       end
        end
      end

      private

      def serialize_value(value)
        case value
        when Types::Base, Loc then value.to_h
        when Struct then value.respond_to?(:kind) ? value.to_h : value
        when Array then value.map { |item| serialize_value(item) }
        when Hash then value.transform_values { |item| serialize_value(item) }
        else value
        end
      end
    end

    def self.node(*members, kind: nil)
      klass = Struct.new(*members, :loc, keyword_init: true) do
        define_method(:kind) { kind }
      end
      unless @node_classes.frozen?
        klass.include(Serializable)
        @node_classes[kind] = klass
      end
      klass
    end

    VarRef = node :name, :type, kind: :var
    Const = node :value, :type, kind: :const
    SelfRef = node :subject, :type, kind: :self
    SelfIndex = node :type, kind: :selfindex

    BinOp = node :op, :lhs, :rhs, :type, kind: :binop
    UnOp = node :op, :operand, :type, kind: :unop
    Cast = node :type, :value, kind: :cast
    RegFieldRef = node :reg, :field, :type, kind: :regfield
    GetField = node :recv, :name, :type, kind: :getfield
    GetElem = node :container, :index, :type, kind: :getelem
    SetElem = node :container, :index, :value, kind: :setelem
    GetEnumVal = node :enum, :key, :type, kind: :enumval
    GetPtr = node :target, :type, kind: :getptr
    MethodCall = node :recv, :name, :args, :ret_type, kind: :mcall
    Call = node :name, :args, :ret_type, kind: :call

    VarDecl = node :name, :type, kind: :vardecl
    Assign = node :target, :value, kind: :assign
    ExprStmt = node :expr, kind: :exprstmt
    If = node :cond, :then_body, :elsif_list, :else_body, kind: :if
    For = node :iter, :from, :to, :body, kind: :for
    Return = node :value, kind: :return
    InitCall = node :field, :args, kind: :initcall

    RegFieldDecl = node :name, :lsb, :size, kind: :regfielddecl
    BitUnionDecl = node :name, :type, :fields, kind: :bituniondecl
    EnumDecl = node :name, :values, kind: :enumdecl
    ConstDecl = node :name, :type, :value, kind: :constdecl
    FieldDecl = node :name, :type, :init_args, :abstract, :inherited, kind: :fielddecl
    PortDecl = node :name, :field, kind: :portdecl
    TypeAliasDecl = node :name, :type, kind: :typealiasdecl
    MethodDecl = node :name, :args, :ret_type, :body, :abstract, :const, :virtual, :override, kind: :methoddecl
    LambdaDecl = node :name, :args, :body, kind: :lambdadecl
    RegisterDecl = node :name, :size, :offset, :access, :seqn, :fields, :methods, :enable_if, :layout,
                        :window, :address,
                        kind: :registerdecl
    class RegisterDecl
      def banked? = !!(seqn || layout)

      def storage_type
        elem = Types::Bits.new(size * 8)
        return Types::Vector.new(elem) if layout

        seqn ? Types::Array.new(elem, seqn) : elem
      end
    end

    CtorDecl = node :args, :inits, :body, :base_args, kind: :ctordecl
    CheckpointDecl = node :entries, kind: :checkpointdecl
    CheckpointValue = node :key, :destination, :encoding, kind: :checkpointvalue
    CheckpointRepeat = node :iter, :count, :entries, kind: :checkpointrepeat
    CheckpointMap = node :destination, :key, :count_type, :iter, :key_name, :value_name, :entries, kind: :checkpointmap
    CheckpointDelegate = node :destination, :prefix, kind: :checkpointdelegate
    CheckpointInherit = node kind: :checkpointinherit
    CheckpointHook = node :name, kind: :checkpointhook
    DeviceDecl = node :name, :registers, :methods, :fields, :enums, :consts, :lambdas, :ctor, :checkpoint, :ports,
                      :bit_unions, kind: :devicedecl
    ComponentDecl = node :name, :methods, :fields, :abstract, :base, :ctor, :type_aliases, kind: :componentdecl
    class ComponentDecl
      def ancestry(components)
        seen = { name => true }
        chain = []
        parent = components[base]
        while parent && !seen[parent.name]
          chain << parent
          seen[parent.name] = true
          parent = components[parent.base]
        end
        chain
      end

      def inheritance_error(components)
        return unless base
        return "unknown base struct '#{base}' for '#{name}'" unless components.key?(base)

        last = ancestry(components).last || self
        "struct inheritance cycle involving '#{name}'" if last.base == name
      end

      def inherited_members(components)
        ancestry(components).reverse_each.flat_map do |parent|
          methods = parent.legacy_constructor ? parent.methods.reject { |method| method.name == :init } : parent.methods
          parent.fields + methods
        end
      end

      def visible_members(components) = inherited_members(components) + fields + methods

      def member_named(name, components)
        visible_members(components).reverse_each.find { |member| member.name == name }
      end

      def legacy_constructor
        methods.find { |method| method.name == :init && !method.abstract } unless abstract || ctor
      end
    end

    Program = node :path, :devices, :components, :objects, :functions, :notice, kind: :program

    KIND_TO_CLASS = @node_classes.freeze
    SIGNATURE_CLASSES = [MethodDecl, LambdaDecl, CtorDecl].freeze

    def self.from_h(h)
      return nil if h.nil?

      klass = KIND_TO_CLASS[h[:kind]]
      raise ArgumentError, "unknown IR node kind: #{h[:kind].inspect}" if klass.nil?

      klass.from_h(h)
    end

    def self.node_type(node)
      return nil if node.nil?

      %i[call mcall].include?(node.kind) ? node.ret_type : node.type
    end
  end
end
