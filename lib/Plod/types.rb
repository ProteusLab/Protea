# frozen_string_literal: true

module Plod
  module Types
    class Base
      def name = raise NotImplementedError

      def to_s = name

      def inspect = "#{self.class.name.split('::').last}(#{name})"

      def ==(other) = other.class == self.class && other.name == name
      alias eql? ==

      def hash = [self.class, name].hash

      def kind = self.class.kind

      def self.kind = name.split('::').last.downcase.to_sym

      def ptr? = false

      def ref? = false

      def bits? = false

      def field? = false

      def array? = false

      def named? = false

      def numeric? = false

      def boolean? = false

      def void? = false

      def deref
        self
      end

      def to_h = { kind: kind }

      def self.from_h(h) = raise NotImplementedError
    end

    class Scalar < Base
      def self.from_h(_h) = new
    end

    class Int < Scalar
      def name = 'int'

      def numeric? = true
    end

    class Bool < Scalar
      def name = 'bool'

      def boolean? = true

      def numeric? = true
    end

    class Str < Scalar
      def name = 'str'
    end

    class Lambda < Scalar
      def name = 'lambda'
    end

    class Callable < Base
      attr_reader :params, :result

      def initialize(params, result)
        unless params.all? { |type| type.is_a?(Base) && !type.void? } && (result.nil? || result.is_a?(Base))
          raise ArgumentError, 'callable requires parameter and return types'
        end

        @params = params
        @result = result unless result&.void?
      end

      def name = "callable(#{params.map(&:name).join(', ')}) -> #{result&.name || 'void'}"

      def to_h = super.merge(params: params.map(&:to_h), result: result&.to_h)

      def self.from_h(h) = new(h.fetch(:params).map { |type| Types.from_h(type) }, Types.from_h(h[:result]))
    end

    class Auto < Scalar
      def name = 'auto'
    end

    class Void < Scalar
      def name = 'void'

      def void? = true
    end

    class SizedBits < Base
      attr_reader :size

      def initialize(size, description)
        unless size.is_a?(Integer) && size.positive?
          raise ArgumentError, "#{description} size must be positive, got #{size}"
        end

        @size = size
      end

      def bits? = true

      def numeric? = true

      def to_h = { kind: kind, size: @size }

      def self.from_h(h) = new(h[:size])
    end

    class Bits < SizedBits
      def initialize(size) = super(size, 'bit vector')

      def name = "b#{@size}"
    end

    class Field < SizedBits
      def initialize(size) = super(size, 'register field')

      def name = "rf#{@size}"

      def field? = true
    end

    class Array < Base
      attr_reader :elem, :size

      def initialize(elem, size)
        raise ArgumentError, "array size must be positive, got #{size}" unless size.is_a?(Integer) && size.positive?
        raise ArgumentError, 'array element type required' unless elem.is_a?(Base)

        @elem = elem
        @size = size
      end

      def name = "#{@elem.name}[#{@size}]"

      def array? = true

      def to_h = { kind: kind, elem: @elem.to_h, size: @size }

      def self.from_h(h) = new(Types.from_h(h[:elem]), h[:size])
    end

    class Vector < Base
      attr_reader :elem

      def initialize(elem)
        raise ArgumentError, 'vector element type required' unless elem.is_a?(Base)

        @elem = elem
      end

      def name = "vector<#{elem.name}>"
      def array? = true
      def to_h = { kind: kind, elem: elem.to_h }
      def self.from_h(h) = new(Types.from_h(h[:elem]))
    end

    class Map < Base
      attr_reader :key, :elem

      def initialize(key, elem)
        raise ArgumentError, 'map key and value types required' unless key.is_a?(Base) && elem.is_a?(Base)

        @key = key
        @elem = elem
      end

      def name = "map<#{key.name},#{elem.name}>"
      def to_h = { kind: kind, key: key.to_h, elem: elem.to_h }
      def self.from_h(h) = new(Types.from_h(h[:key]), Types.from_h(h[:elem]))
    end

    # Built-in member signatures shared by the frontend and semantic checker.
    def self.member_signature(type, name, argc)
      return (name == :call ? [type.params, type.result] : nil) if type.is_a?(Callable)

      collection_signature(type, name, argc)
    end

    def self.collection_signature(type, name, argc)
      numeric_index = Int.new
      void = nil
      collection = type.is_a?(Vector) || type.is_a?(Array) || type.is_a?(Map) || type.is_a?(Str)
      return nil unless collection

      case name
      when :size then [[], Int.new]
      when :empty then [[], Bool.new]
      when :at
        key = type.is_a?(Map) ? type.key : numeric_index
        elem = type.is_a?(Str) ? Bits.new(8) : type.elem
        [[key], elem]
      when :resize
        return nil unless type.is_a?(Vector)

        [argc == 2 ? [numeric_index, type.elem] : [numeric_index], void]
      when :push
        type.is_a?(Vector) ? [[type.elem], void] : nil
      when :clear
        type.is_a?(Vector) || type.is_a?(Map) ? [[], void] : nil
      when :put
        type.is_a?(Map) ? [[type.key, type.elem], void] : nil
      when :firstKey then type.is_a?(Map) ? [[], type.key] : nil
      when :firstValue then type.is_a?(Map) ? [[], type.elem] : nil
      when :eraseFirst then type.is_a?(Map) ? [[], void] : nil
      end
    end

    module PointerLike
      attr_reader :stored

      def ptr? = is_a?(Ptr)

      def ref? = is_a?(Ref)

      def deref = @stored
    end

    class Ptr < Base
      include PointerLike

      def initialize(stored)
        raise ArgumentError, 'pointer target type required' unless stored.is_a?(Base)

        @stored = stored
      end

      def name = "ptr(#{@stored.name})"

      def to_h = { kind: kind, stored: @stored.to_h }

      def self.from_h(h) = new(Types.from_h(h[:stored]))
    end

    class Ref < Base
      include PointerLike

      attr_reader :const

      def initialize(stored, const: nil)
        raise ArgumentError, 'reference target type required' unless stored.is_a?(Base)

        @stored = stored
        @const = const
      end

      def name = "#{'const_' if const}ref(#{@stored.name})"

      def to_h
        data = { kind: kind, stored: @stored.to_h }
        data[:const] = true if const
        data
      end

      def self.from_h(h) = new(Types.from_h(h[:stored]), const: h[:const])
    end

    class Named < Base
      attr_reader :id

      def initialize(id)
        raise ArgumentError, 'named type identifier required' if id.nil? || id.to_s.empty?

        @id = id.to_sym
      end

      def name = @id.to_s

      def named? = true

      def to_h = { kind: kind, id: @id }

      def self.from_h(h) = new(h[:id])
    end

    CLASSES = {
      int: Int, bool: Bool, str: Str, lambda: Lambda, callable: Callable, auto: Auto, void: Void,
      bits: Bits, field: Field, array: Array, vector: Vector, map: Map, ptr: Ptr, ref: Ref, named: Named
    }.freeze

    def self.from_h(h)
      return nil if h.nil?

      klass = CLASSES[h[:kind].to_sym]
      raise ArgumentError, "unknown type kind: #{h[:kind]}" if klass.nil?

      klass.from_h(h)
    end

    module Sugar
      INT = Types::Int.new.freeze
      BOOL = Types::Bool.new.freeze
      STRING = Types::Str.new.freeze
      LAMBDA = Types::Lambda.new.freeze
      AUTO = Types::Auto.new.freeze

      def Int = INT

      def Bool = BOOL

      def String = STRING

      def Auto = AUTO

      def B(size) = Types::Bits.new(size)

      def Ptr(type) = Types::Ptr.new(type)

      def Ref(type, **options)
        const = options.delete(:Const)
        raise ArgumentError, "unknown reference options: #{options.keys.join(', ')}" unless options.empty?

        Types::Ref.new(type, const: const)
      end

      def Callable(*params, **options)
        result = options.delete(:Ret)
        raise ArgumentError, "unknown callable options: #{options.keys.join(', ')}" unless options.empty?

        Types::Callable.new(params, result)
      end

      def Array(type, size) = Types::Array.new(type, size)

      def Vector(type) = Types::Vector.new(type)

      def Map(key, elem) = Types::Map.new(key, elem)
    end

    MAX_BITS = 4096

    module BitSugar
      (1..MAX_BITS).each do |n|
        define_method("B#{n}") { Types::Bits.new(n) }
      end
    end
  end
end
