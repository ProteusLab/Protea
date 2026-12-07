
# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'Utility/type'

module CodeGen
  # Emits C++ that builds dstogov/ir nodes for instruction semantics.
  class IrGenerator
    SIGNED_TYPES = %i[s8 s16 s32 s64].freeze
    UNSIGNED_TYPES = %i[b8 b16 b32 b64 u8 u16 u32 u64].freeze

    # The caller supplies CPU/Instruction declarations, IR headers and <cstddef>.
    # Like the interpreter's do-functions, this emits semantics only: PC advance
    # and instruction counting belong to the execution engine.
    def self.generate_function(instruction, regfiles)
      emitter = Utility::GenEmitter.new
      mapping = instruction[:operand_list].each_with_index.to_h do |name, index|
        [name, "insn.operand#{index}"]
      end
      generator = new(emitter, mapping, regfiles)

      emitter.emit_line("void emit#{instruction[:name].to_s.upcase}(ir_ctx *ctx, ir_ref cpu, const prot::isa::Instruction &insn) {")
      emitter.increase_indent
      instruction[:code][:tree].each { |node| generator.generate_statement(node) }
      emitter.decrease_indent
      emitter.emit_line('}')
      emitter.to_s
    rescue RuntimeError => error
      raise "#{instruction[:name]}: #{error.message}"
    end

    def initialize(emitter, mapping, regfiles)
      @emitter = emitter
      @mapping = mapping
      @regfiles = regfiles.to_h { |regfile| [regfile[:name], regfile] }
      pc = regfiles.flat_map { |regfile| regfile[:regs] }.find { |reg| reg[:attrs].include?(:pc) }
      @pc_name = pc[:name] if pc
      @variables = {}
      @assigned = {}
    end

    def generate_statement(operation)
      operands = operation[:oprnds]
      case operation[:name]

      when :new_var
        var = operands[0]
        check_ir_type(var)

        name = var[:name]
        if @variables.key?(name)
          raise "duplicate variable #{name}"
        end

        @variables[name] = var[:type]
        @emitter.emit_line("ir_ref #{name} = IR_UNUSED;")

      when :readReg
        dst, reg = operands
        regfile, index = register(reg)
        load = "ir_LOAD_U32(#{register_address(regfile, index)})"
        zero = zero_condition(regfile, index)
        load = "(#{zero}) ? ir_CONST_U32(0) : #{load}" unless zero.empty?
        assign(dst, convert(load, :u32, dst[:type]))

      when :cast, :let
        dst, src = operands
        assign(dst, value(src, dst[:type]))

      when :add, :sub, :mul, :div, :rem, :and, :or, :xor
        dst, lhs, rhs = operands
        type = dst[:type]
        opcode = operation[:name] == :rem ? 'MOD' : operation[:name].to_s.upcase
        assign(dst, "ir_#{opcode}_#{ir_type(type)}(#{value(lhs, type)}, #{value(rhs, type)})")

      when :shl, :shr
        dst, lhs, rhs = operands
        type = dst[:type]
        opcode = if operation[:name] == :shl
                   'SHL'
                 else
                   SIGNED_TYPES.include?(type) ? 'SAR' : 'SHR'
                 end
        assign(dst, "ir_#{opcode}_#{ir_type(type)}(#{value(lhs, type)}, #{value(rhs, :u32)})")

      when :eq, :ne, :lt, :le, :gt, :ge
        dst, lhs, rhs = operands
        type = lhs[:type] == :iconst ? rhs[:type] : lhs[:type]
        opcode = operation[:name].to_s.upcase
        if !%i[eq ne].include?(operation[:name]) && !SIGNED_TYPES.include?(type)
          opcode = "U#{opcode}"
        end
        assign(dst, "ir_#{opcode}(#{value(lhs, type)}, #{value(rhs, type)})")

      when :select
        dst, condition, if_true, if_false = operands
        type = dst[:type]
        assign(dst, "ir_COND_#{ir_type(type)}(#{value(condition)}, #{value(if_true, type)}, #{value(if_false, type)})")

      when :branch
        target = operands[0]
         @emitter.emit_line("ir_STORE(#{pc_address}, #{value(target, :u32)});")

      when :writeReg
        reg, src = operands
        regfile, index = register(reg)
        store = "ir_STORE(#{register_address(regfile, index)}, #{value(src, :u32)});"
        zero = zero_condition(regfile, index)
        if zero.empty?
          @emitter.emit_line(store)
        else
          @emitter.emit_line("if (!(#{zero})) {")
          @emitter.increase_indent
          @emitter.emit_line(store)
          @emitter.decrease_indent
          @emitter.emit_line('}')
        end

      when :extract
        dst, src, hi, lo = operands
        shifted = "ir_SHR_#{ir_type(src[:type])}(#{value(src)}, ir_CONST_U32(#{lo[:value]}))"
        assign(dst, convert(shifted, src[:type], dst[:type]))

      when :readMem
        dst, addr = operands
        call = "ir_CALL_2(IR_U32, ir_CONST_ADDR(readMemory<#{cpp_type(dst[:type])}>), cpu, #{value(addr, :u32)})"
        assign(dst, convert(call, :u32, dst[:type]))

      when :writeMem
        addr, src = operands
        @emitter.emit_line("ir_CALL_3(IR_VOID, ir_CONST_ADDR(writeMemory<#{cpp_type(src[:type])}>), cpu, #{value(addr, :u32)}, #{value(src, :u32)});")

      when :sysCall
        @emitter.emit_line('ir_CALL_1(IR_VOID, ir_CONST_ADDR(callSysCall), cpu);')

      when :zext
        dst, src = operands
        check_ir_type(src)
        src_bits = Utility.get_type(src[:type]).bitsize
        dst_bits = Utility.get_type(dst[:type]).bitsize
        raise "zext cannot narrow #{src[:type]} to #{dst[:type]}" if src_bits > dst_bits

        if src_bits == dst_bits
          assign(dst, value(src, dst[:type]))
        else
          assign(dst, "ir_ZEXT_#{ir_type(dst[:type])}(#{value(src)})")
        end

      when :ashr
        dst, lhs, rhs = operands
        type = dst[:type]
        assign(dst, "ir_SAR_#{ir_type(type)}(#{value(lhs, type)}, #{value(rhs, :u32)})")

      else
        raise "operation #{operation[:name]} is not supported"
      end
    end

    private

    def check_ir_type(operand)
      type = operand[:type]
      if operand[:regset].nil? &&
         (type == :b1 || SIGNED_TYPES.include?(type) || UNSIGNED_TYPES.include?(type))
        return
      end
      raise "Type is not supported by ir backend: #{operand.inspect}"
    end

    def ir_type(type)
      return 'BOOL' if type == :b1
      "#{SIGNED_TYPES.include?(type) ? 'I' : 'U'}#{Utility.get_type(type).bitsize}"
    end

    def cpp_type(type)
      return 'bool' if type == :b1
      "#{SIGNED_TYPES.include?(type) ? 'int' : 'uint'}#{Utility.get_type(type).bitsize}_t"
    end

    def convert(expression, from, to)
      return expression if ir_type(from) == ir_type(to)
      return "ir_NE(#{expression}, ir_CONST_#{ir_type(from)}(0))" if to == :b1
      if from == :b1 && SIGNED_TYPES.include?(to)
        return "ir_COND_#{ir_type(to)}(#{expression}, ir_CONST_#{ir_type(to)}(-1), ir_CONST_#{ir_type(to)}(0))"
      end

      src = Utility.get_type(from)
      dst = Utility.get_type(to)
      opcode = if src.bitsize < dst.bitsize
                 from != :b1 && (SIGNED_TYPES.include?(from) || SIGNED_TYPES.include?(to)) ? 'SEXT' : 'ZEXT'
               elsif src.bitsize > dst.bitsize
                 'TRUNC'
               else
                 'BITCAST'
               end
      "ir_#{opcode}_#{ir_type(to)}(#{expression})"
    end

    def variable(operand)
      check_ir_type(operand)
      name = operand[:name]
      if @variables[name] == operand[:type]
        return name
      end

      raise "undeclared variable or mismatched type: #{name}"
    end

    def value(operand, type = operand[:type])
      if operand[:type] == :iconst
        return "ir_CONST_#{ir_type(type)}(static_cast<#{cpp_type(type)}>(#{operand[:value]}))"
      end

      if operand[:name] == @pc_name
        return convert("ir_LOAD_U32(#{pc_address})", :u32, type)
      elsif @mapping.key?(operand[:name]) && operand[:regset].nil?
        check_ir_type(operand)
        constant = "ir_CONST_#{ir_type(operand[:type])}(static_cast<#{cpp_type(operand[:type])}>(#{@mapping[operand[:name]]}))"
        return convert(constant, operand[:type], type)
      end

      name = variable(operand)
      if !@assigned[name]
        raise "read of uninitialized variable #{name}"
      end

      convert(name, operand[:type], type)
    end

    def assign(operand, expression)
      name = variable(operand)
      @emitter.emit_line("#{name} = #{expression};")
      @assigned[name] = true
    end

    def register(operand)
      regfile = @regfiles[operand[:regset]]
      index = @mapping[operand[:name]]
      valid = operand[:type] == :r32 && regfile && index &&
              regfile[:regs].all? { |reg| reg[:size] == 32 && !reg[:attrs].include?(:pc) }
      if !valid
        raise "unsupported register operand #{operand.inspect}"
      end

      [regfile, index]
    end

    def register_address(regfile, index)
      offset = "offsetof(prot::state::CPU, m_#{regfile[:name]}) + sizeof(uint32_t) * #{index}"
      "ir_ADD_A(cpu, ir_CONST_ADDR(#{offset}))"
    end

    def pc_address
      'ir_ADD_A(cpu, ir_CONST_ADDR(offsetof(prot::state::CPU, m_pc)))'
    end
 
    def zero_condition(regfile, index)
      regfile[:regs].each_index.filter_map do |reg_index|
        if regfile[:regs][reg_index][:attrs].include?(:zero)
          "#{index} == #{reg_index}"
        end
      end.join(' || ')
    end
  end
end
