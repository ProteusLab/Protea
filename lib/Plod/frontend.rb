# frozen_string_literal: true

require_relative 'diagnostics'
require_relative 'env'
require_relative 'ir'
require_relative 'types'
require_relative 'body'
require_relative 'decl'
require_relative 'checkpoint'

module Plod
  class Frontend
    attr_reader :program, :diag, :file_env

    def initialize
      @program = IR::Program.new(path: nil, devices: [], components: [], objects: {}, functions: {})
      @diag = DiagnosticBag.new
      @components = {}
      @file_env = Env.new
      @blocks = {}.compare_by_identity
    end

    def self.load_file(path)
      frontend = new
      frontend.load_file(path)
      frontend
    end

    def self.load_source(source, path = '(source)')
      frontend = new
      frontend.load_source(source, path)
      frontend
    end

    def load_file(path)
      load_source(File.read(path), path.to_s)
    end

    def load_source(source, path)
      @program.path = path
      notice = source[/^# PLOD source notice begin\n(.*?)^# PLOD source notice end/m, 1]
      @program.notice = notice.lines.map { |l| l.sub(/^# /, '') }.join.chomp if notice
      file_context = FileContext.new(self)
      safely(path) { file_context.instance_eval(source, path) }
      evaluate_program!
      @program
    end

    def component(name)
      @components[name.to_sym]
    end

    def component_members(component)
      component.visible_members(@components)
    end

    def component_member(component, name)
      component.member_named(name, @components)
    end

    def lookup_type(name)
      Types::Named.new(name) if @components.key?(name.to_sym)
    end

    def type_declared?(name)
      @components.key?(name.to_sym)
    end

    def known_names_hint
      names = (@components.keys + @program.objects.keys).take(8)
      names.empty? ? '' : " (known types and objects: #{names.join(', ')}, ...)"
    end

    def note_late_bound(note, loc)
      @diag.warning("late-bound call: #{note}", loc)
    end

    def defer(decl, role = :body, &block)
      (@blocks[decl] ||= {})[role] = block
    end

    def deferred(decl, role = :body)
      @blocks.dig(decl, role)
    end

    def add_method(decl, method, &block)
      decl.methods << method
      defer(method, &block) if block
      nil
    end

    def add_constructor(decl, args, &block)
      decl.ctor = IR::CtorDecl.new(args: args, inits: [], body: block ? [] : nil, loc: Loc.capture)
      defer(decl.ctor, &block) if block
      nil
    end

    def register_component(decl)
      name = decl.name
      if @components.key?(name) || @program.devices.any? { |d| d.name == name }
        raise Plod::Error.new("duplicate declaration of '#{name}'", decl.loc)
      end

      @components[name] = decl
      @program.components << decl
    end

    def register_device(decl)
      if @program.devices.any? { |d| d.name == decl.name } || @components.key?(decl.name)
        raise Plod::Error.new("duplicate declaration of '#{decl.name}'", decl.loc)
      end

      @program.devices << decl
    end

    def register_object(name, type, loc)
      if @program.objects.key?(name) || @file_env.defined_here?(name)
        raise Plod::Error.new("duplicate abstract object '#{name}'", loc)
      end

      @program.objects[name] = type
      @file_env.define_local(name, type)
      nil
    end

    def register_function(decl)
      raise Plod::Error.new("duplicate abstract method '#{decl.name}'", decl.loc) if @file_env.defined_here?(decl.name)

      @program.functions[decl.name] = decl
      @file_env.define(decl.name, Binding.new(:fn, decl))
      nil
    end

    private

    def safely(where)
      yield
    rescue Plod::Error => e
      @diag.error(e.message, e.diagnostic.loc)
    rescue StandardError => e
      @diag.error("internal error while processing #{where}: #{e.class}: #{e.message}", nil)
    end

    def evaluate_program!
      @program.components.each { |c| eval_component(c) }
      @program.devices.each { |d| eval_device(d) }
    end

    def eval_component(component)
      return if component.abstract

      env = Env.new(@file_env)
      component_members(component).each do |member|
        binding = member.is_a?(IR::FieldDecl) ? Binding.new(:var, nil, type: member.type) : Binding.new(:fn, member)
        env.define(member.name, binding)
      end

      eval_methods(component.methods, env, component.name)
      eval_ctor(component, env)
    end

    def eval_device(device)
      device_env = build_device_env(device)

      eval_methods(device.methods, device_env, device.name)
      device.registers.each { |r| eval_register(device, device_env, r) }
      device.lambdas.each { |l| eval_body(l, device_env, "lambda #{device.name}.#{l.name}") }
      eval_ctor(device, device_env)
      return unless device.checkpoint

      ctx = CheckpointContext.new(self, Env.new(device_env))
      safely("checkpoint of #{device.name}") { ctx.focus_eval(&deferred(device.checkpoint)) }
      device.checkpoint.entries = ctx.final_stmts
    end

    def build_device_env(device)
      env = Env.new(@file_env)
      device.registers.each { |r| env.define(r.name, Binding.new(:reg, r)) }
      device.fields.each { |f| env.define_local(f.name, f.type) }
      device.consts.each { |c| env.define_local(c.name, c.type) }
      device.enums.each { |e| env.define(e.name, Binding.new(:enum, e)) }
      device.methods.each { |m| env.define(m.name, Binding.new(:fn, m)) }
      env.define(:__this__, Binding.new(:self, IR::SelfRef.new(subject: :device, type: nil, loc: device.loc)))
      env
    end

    def eval_register(device, device_env, reg)
      if (address = deferred(reg, :address))
        ctx = BodyContext.new(self, Env.new(device_env))
        safely("address of #{device.name}.#{reg.name}") do
          reg.address = ctx.consume_value(ctx.focus_eval(&address)).node
          raise Plod::Error, 'Address must be a single expression' unless ctx.final_stmts.empty?
        end
      end
      if (layout = deferred(reg, :layout))
        ctx = LayoutContext.new(self, Env.new(device_env), reg)
        safely("layout of #{device.name}.#{reg.name}") { ctx.focus_eval(&layout) }
      end
      reg_env = Env.new(device_env)
      storage_type = reg.storage_type
      self_ref = IR::SelfRef.new(subject: :register, type: storage_type, loc: reg.loc)
      reg.fields.each do |f|
        field_ref = IR::RegFieldRef.new(reg: self_ref, field: f.name, type: Types::Field.new(f.size), loc: f.loc)
        reg_env.define(f.name, Binding.new(:regfield, field_ref))
      end
      reg.methods.each { |m| reg_env.define(m.name, Binding.new(:regfn, m)) }
      reg_env.define(:__this__, Binding.new(:self, self_ref))

      banked = reg.banked? ? reg : nil
      eval_methods(reg.methods, reg_env, "#{device.name}.#{reg.name}", banked: banked)
      enable_if = deferred(reg, :enable_if)
      return unless enable_if

      ctx = BodyContext.new(self, Env.new(reg_env))
      result = safely("enableIf of #{device.name}.#{reg.name}") { ctx.focus_eval(&enable_if) }
      stmts = ctx.final_stmts
      if result.is_a?(Expr)
        reg.enable_if = result.node
      elsif stmts.size == 1 && stmts.first.kind == :exprstmt
        reg.enable_if = stmts.first.expr
      else
        @diag.error("enableIf of #{device.name}.#{reg.name} must be a single boolean expression", reg.loc)
      end
    end

    def eval_methods(methods, env, owner, banked: nil)
      methods.each do |method|
        eval_body(method, env, "method #{owner}.#{method.name}", banked: banked) unless method.abstract
      end
    end

    def eval_body(decl, env, description, banked: nil)
      body_env = argument_env(env, decl.args, banked: banked)
      ctx = BodyContext.new(self, body_env, banked: banked)
      safely(description) { ctx.focus_eval(&deferred(decl)) }
      decl.body = ctx.final_stmts
    end

    def argument_env(env, args, banked: nil)
      scope = Env.new(env)
      scope.define_local(:cid, Types::Int.new) if banked
      args.each { |name, type| scope.define_local(name, type) }
      scope
    end

    def eval_ctor(decl, env)
      ctor = decl.ctor
      return unless ctor

      ctx = CtorContext.new(self, argument_env(env, ctor.args), ctor, component: decl.is_a?(IR::ComponentDecl))
      safely("constructor of #{decl.name}") { ctx.focus_eval(&deferred(ctor)) }
    end

    class FileContext < DeclContext
      def initialize(frontend)
        @frontend = frontend
      end

      def Device(name, &block)
        raise Plod::Error.new("Device #{name} requires a body", Loc.capture) if block.nil?

        ctx = DeviceDeclContext.new(@frontend, name)
        ctx.instance_eval(&block)
        @frontend.register_device(ctx.decl)
        nil
      end

      def Struct(name, **options, &block)
        raise Plod::Error.new("Struct #{name} requires a body", Loc.capture) if block.nil?

        declare_component(name, options, abstract: false, &block)
      end

      def AbstractStruct(name, **options, &)
        declare_component(name, options, abstract: true, &)
      end

      def AbstractObject(name, type)
        expect_type!(type, "abstract object #{name}")
        @frontend.register_object(name.to_sym, type, Loc.capture)
        nil
      end

      def AbstractMethod(name, **args)
        method = DeclContext.method_decl(self, name, args, "abstract method #{name}", abstract: true)
        @frontend.register_function(method)
        nil
      end

      private

      def declare_component(name, options, abstract:, &block)
        base = options.delete(:Base)
        unless base.nil? || base.is_a?(Symbol)
          raise Plod::Error.new("base of #{name} must be a struct name", Loc.capture)
        end
        raise Plod::Error.new("unknown struct options: #{options.keys.join(', ')}", Loc.capture) unless options.empty?

        ctx = ComponentDeclContext.new(@frontend, name, abstract: abstract, base: base)
        ctx.instance_eval(&block) if block
        @frontend.register_component(ctx.decl)
        nil
      end
    end
  end
end
