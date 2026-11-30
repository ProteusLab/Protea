# frozen_string_literal: true

require_relative 'slate'
require_relative 'env'
require_relative 'ir'
require_relative 'types'

module Plod
  class DeclContext < Slate
    include Types::Sugar
    include Types::BitSugar

    def expect_type!(value, what)
      return value if value.is_a?(Types::Base)

      raise Plod::Error.new("#{what}: expected a type, got #{value.inspect}", Loc.capture)
    end

    def process_signature(args, what)
      ret_type = args.delete(:Ret)
      expect_type!(ret_type, "return type of #{what}") unless ret_type.nil?
      processed = args.map do |name, type|
        expect_type!(type, "argument #{name} of #{what}")
        [name.to_sym, type]
      end
      [processed, ret_type]
    end

    def method_missing(name, *args)
      type = @frontend.lookup_type(name)
      return type if type && args.empty?

      raise Plod::Error.new("unknown name or type '#{name}'#{@frontend.known_names_hint}", Loc.capture)
    end

    def respond_to_missing?(name, _include_private = false)
      @frontend.type_declared?(name) || super
    end

    def self.method_decl(context, name, args, description, abstract: false, **flags)
      args_list, ret_type = context.process_signature(args, description)
      IR::MethodDecl.new(
        name: name.to_sym, args: args_list, ret_type: ret_type,
        body: abstract ? nil : [], abstract: abstract, loc: Loc.capture, **flags
      )
    end
  end

  class EnumDeclContext < Slate
    def initialize(decl)
      @decl = decl
    end

    def method_missing(name, value)
      unless value.is_a?(Integer)
        raise Plod::Error.new("enum value #{name} must be an integer, got #{value.inspect}",
                              Loc.capture)
      end

      @decl.values[name.to_sym] = value
      nil
    end

    def respond_to_missing?(_name, _include_private = false)
      true
    end
  end

  module BitFieldDeclarations
    def Field(name, lsb, size = 1)
      if lsb.is_a?(Range)
        size = lsb.last - lsb.first + 1
        lsb = lsb.first
      elsif lsb.is_a?(Array)
        size = lsb[1] - lsb[0] + 1
        lsb = lsb[0]
      end
      unless lsb.is_a?(Integer) && size.is_a?(Integer) && lsb >= 0 && size >= 1
        raise Plod::Error.new("invalid bit field '#{name}': use Field(:name, lsb, size) or Field(:name, lo..hi)",
                              Loc.capture)
      end

      @decl.fields << IR::RegFieldDecl.new(name: name.to_sym, lsb: lsb, size: size, loc: Loc.capture)
      nil
    end
  end

  class BitUnionDeclContext < Slate
    include BitFieldDeclarations

    def initialize(decl)
      @decl = decl
    end
  end

  class RegisterDeclContext < DeclContext
    include BitFieldDeclarations

    attr_reader :decl

    def initialize(frontend, name, props)
      @frontend = frontend
      @decl = IR::RegisterDecl.new(
        name: name,
        size: props[:size],
        offset: props[:offset],
        access: self.class.normalize_access(props[:type] || :rw),
        seqn: props[:seqn],
        window: props[:window],
        fields: [],
        methods: [],
        enable_if: nil,
        loc: Loc.capture
      )
    end

    def self.normalize_access(value)
      return :rw if value.nil?

      symbol = value.to_sym
      unless %i[ro wo rw].include?(symbol)
        raise Plod::Error.new("invalid register access type '#{value}' (use :ro, :wo or :rw)", Loc.capture)
      end

      symbol
    end

    def Size(value)
      @decl.size = value
    end

    def Offset(value)
      @decl.offset = value
    end

    def Type(value)
      @decl.access = self.class.normalize_access(value)
    end

    def Window(value)
      @decl.window = value
    end

    def Seqn(value)
      @decl.seqn = value
    end

    def Layout(&block)
      raise Plod::Error.new('Layout requires a body', Loc.capture) unless block
      raise Plod::Error.new('Layout cannot be combined with Seqn', Loc.capture) if @decl.seqn

      @decl.layout = []
      @frontend.defer(@decl, :layout, &block)
    end

    def EnableIf(&)
      @frontend.defer(@decl, :enable_if, &)
      nil
    end

    def Address(&block)
      raise Plod::Error.new('Address requires a body', Loc.capture) unless block
      raise Plod::Error.new('duplicate Address declaration', Loc.capture) if @frontend.deferred(@decl, :address)

      @frontend.defer(@decl, :address, &block)
    end

    def Method(name, **args, &block)
      raise Plod::Error.new("register method '#{name}' requires a body", Loc.capture) if block.nil?

      method = DeclContext.method_decl(self, name, args, "register method #{name}")
      if @decl.banked? && method.args.any? { |n, _| n == :cid }
        raise Plod::Error.new(
          "banked register method '#{name}': 'cid' is the implicit bank index; remove the parameter " \
          '(it is available inside the body, and Self denotes the addressed element)', Loc.capture
        )
      end
      @frontend.add_method(@decl, method, &block)
    end
  end

  class ComponentDeclContext < DeclContext
    attr_reader :decl

    def initialize(frontend, name, abstract:, base:)
      @frontend = frontend
      @decl = IR::ComponentDecl.new(
        name: name, methods: [], fields: [], abstract: abstract, base: base, loc: Loc.capture
      )
    end

    def Method(name, **args, &block)
      abstract = @decl.abstract
      raise Plod::Error.new("abstract struct method '#{name}' must not have a body", Loc.capture) if abstract && block
      raise Plod::Error.new("struct method '#{name}' requires a body", Loc.capture) if !abstract && block.nil?

      declare_method(name, args, abstract: abstract, &block)
    end

    def AbstractMethod(name, **args)
      args[:Virtual] = true
      declare_method(name, args, abstract: true)
    end

    def TypeAlias(name, type)
      expect_type!(type, "type alias #{name}")
      (@decl.type_aliases ||= []) << IR::TypeAliasDecl.new(name: name.to_sym, type: type, loc: Loc.capture)
      nil
    end

    def Field(name, type)
      expect_type!(type, "field #{name}")
      @decl.fields << IR::FieldDecl.new(
        name: name.to_sym, type: type, init_args: [], abstract: false, loc: Loc.capture
      )
      nil
    end

    def Constructor(**args, &block)
      raise Plod::Error.new("struct #{@decl.name} already has a constructor", Loc.capture) if @decl.ctor

      abstract = @decl.abstract
      if (abstract && block) || (!abstract && block.nil?)
        message = abstract ? 'cannot have a body' : 'requires a body'
        raise Plod::Error.new("constructor of #{@decl.name} #{message}", Loc.capture)
      end

      args_list, = process_signature(args, "constructor of #{@decl.name}")
      @frontend.add_constructor(@decl, args_list, &block)
    end

    private

    def declare_method(name, args, abstract:, &)
      flags = { const: args.delete(:Const), virtual: args.delete(:Virtual), override: args.delete(:Override) }
      method = DeclContext.method_decl(self, name, args, "method #{name}", abstract: abstract, **flags)
      @frontend.add_method(@decl, method, &)
    end
  end

  class DeviceDeclContext < DeclContext
    attr_reader :decl

    def initialize(frontend, name)
      @frontend = frontend
      @decl = IR::DeviceDecl.new(
        name: name, registers: [], methods: [], fields: [], enums: [], consts: [],
        lambdas: [], ctor: nil, loc: Loc.capture
      )
    end

    def Register(name, **kwargs, &block)
      check_dup(@decl.registers.map(&:name), name, 'register')
      size = kwargs.delete(:Size)
      offset = kwargs.delete(:Offset)
      type = kwargs.delete(:Type) || :rw
      seqn = kwargs.delete(:Seqn)
      window = kwargs.delete(:Window)
      unless kwargs.empty?
        raise Plod::Error.new(
          "unknown register propert#{kwargs.size == 1 ? 'y' : 'ies'}: " \
          "#{kwargs.keys.join(', ')} (use Size:, Offset:, Type:, Seqn:, Window:)", Loc.capture
        )
      end

      reg_ctx = RegisterDeclContext.new(@frontend, name,
                                        { size: size, offset: offset, type: type, seqn: seqn, window: window })
      reg_ctx.instance_eval(&block) if block
      @decl.registers << reg_ctx.decl
      nil
    end

    def Checkpoint(&block)
      raise Plod::Error.new('Checkpoint requires a body', Loc.capture) unless block
      raise Plod::Error.new('duplicate Checkpoint declaration', Loc.capture) if @decl.checkpoint

      @decl.checkpoint = IR::CheckpointDecl.new(entries: [], loc: Loc.capture)
      @frontend.defer(@decl.checkpoint, &block)
    end

    def BitUnion(name, type, &block)
      expect_type!(type, "bit union #{name}")
      raise Plod::Error.new("bit union #{name} requires a body", Loc.capture) unless block

      decl = IR::BitUnionDecl.new(name: name.to_sym, type: type, fields: [], loc: Loc.capture)
      BitUnionDeclContext.new(decl).instance_eval(&block)
      (@decl.bit_unions ||= []) << decl
      nil
    end

    def Method(name, **args, &block)
      raise Plod::Error.new("device method '#{name}' requires a body", Loc.capture) if block.nil?

      check_dup(@decl.methods.map(&:name), name, 'method')
      const = args.delete(:Const)
      method = DeclContext.method_decl(self, name, args, "device method #{name}", const: const)
      @frontend.add_method(@decl, method, &block)
    end

    def AbstractMethod(name, **args)
      check_dup(@decl.methods.map(&:name), name, 'method')
      method = DeclContext.method_decl(self, name, args, "abstract method #{name}", abstract: true)
      @frontend.add_method(@decl, method)
    end

    def Field(name, type, *init_args)
      check_dup(@decl.fields.map(&:name), name, 'field')
      expect_type!(type, "field #{name}")
      init_args.each do |arg|
        if arg.is_a?(Integer) || arg.is_a?(String) || arg.is_a?(TrueClass) || arg.is_a?(FalseClass) || arg.is_a?(IR::LambdaDecl)
          next
        end

        raise Plod::Error.new("field #{name}: init arguments must be constants or Lambda, got #{arg.inspect}",
                              Loc.capture)
      end

      @decl.fields << IR::FieldDecl.new(
        name: name.to_sym, type: type, init_args: init_args, abstract: false, loc: Loc.capture
      )
      nil
    end

    def AbstractField(name, type)
      declare_external_field(name, type)
    end

    def InheritedField(name, type)
      declare_external_field(name, type, inherited: true)
    end

    def BindPort(name, field)
      ports = (@decl.ports ||= [])
      check_dup(ports.map(&:name), name, 'port')
      ports << IR::PortDecl.new(name: name.to_sym, field: field.to_sym, loc: Loc.capture)
      nil
    end

    def declare_external_field(name, type, inherited: nil)
      check_dup(@decl.fields.map(&:name), name, 'field')
      expect_type!(type, "abstract field #{name}")
      @decl.fields << IR::FieldDecl.new(
        name: name.to_sym, type: type, init_args: [], abstract: true, inherited: inherited, loc: Loc.capture
      )
      nil
    end
    private :declare_external_field

    def Enum(name, &block)
      check_dup(@decl.enums.map(&:name), name, 'enum')
      enum_decl = IR::EnumDecl.new(name: name.to_sym, values: {}, loc: Loc.capture)
      raise Plod::Error.new("enum #{name} requires a body", Loc.capture) if block.nil?

      EnumDeclContext.new(enum_decl).instance_eval(&block)
      @decl.enums << enum_decl
      nil
    end

    def Const(name, type, value)
      check_dup(@decl.consts.map(&:name), name, 'constant')
      expect_type!(type, "constant #{name}")
      unless value.is_a?(Integer) || value.is_a?(String) || value.is_a?(TrueClass) || value.is_a?(FalseClass)
        raise Plod::Error.new("constant #{name}: value must be an integer, string or boolean, got #{value.inspect}",
                              Loc.capture)
      end

      @decl.consts << IR::ConstDecl.new(name: name.to_sym, type: type, value: value, loc: Loc.capture)
      nil
    end

    def Lambda(**args, &block)
      raise Plod::Error.new('Lambda requires a body', Loc.capture) if block.nil?

      args_list, = process_signature(args, 'lambda')
      lambda_decl = IR::LambdaDecl.new(
        name: :"lambda_#{@decl.lambdas.size}", args: args_list, body: [], loc: Loc.capture
      )
      @decl.lambdas << lambda_decl
      @frontend.defer(lambda_decl, &block)
      lambda_decl
    end

    def Constructor(**args, &block)
      raise Plod::Error.new('device already has a constructor', Loc.capture) if @decl.ctor

      raise Plod::Error.new('Constructor requires a body', Loc.capture) if block.nil?

      args_list, = process_signature(args, 'constructor')
      @frontend.add_constructor(@decl, args_list, &block)
    end

    private

    def check_dup(names, name, what)
      raise Plod::Error.new("duplicate #{what} '#{name}'", Loc.capture) if names.include?(name.to_sym)
    end
  end
end
