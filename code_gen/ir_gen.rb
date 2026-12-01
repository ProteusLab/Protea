
# frozen_string_literal: true

require 'Utility/gen_emitter'

module CodeGen
  # Emits C++ that builds dstogov/ir nodes for instruction semantics.
  class IrGenerator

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
        scalar_type!(var)

        name = var[:name]
        if @variables.key?(name)
          raise "duplicate variable #{name}"
        end

        @variables[name] = var[:type]
        @emitter.emit_line("ir_ref #{name} = IR_UNUSED;")

      when :readReg
        dst, reg = operands
        regfile, index = register(reg)
        type = ir_type(dst[:type])
        load = "ir_LOAD_#{type}(#{register_address(regfile, index)})"
        zero = zero_condition(regfile, index)
        assign(dst, zero.empty? ? load : "(#{zero}) ? ir_CONST_#{type}(0) : #{load}")

      when :cast
        dst, src = operands
        word_type!(dst)
        word_type!(src)
        assign(dst, value(src, dst[:type]))

      when :add
        dst, lhs, rhs = operands
        word_type!(dst)
        type = dst[:type]
        assign(dst, "ir_ADD_#{ir_type(type)}(#{value(lhs, type)}, #{value(rhs, type)})")

      when :sub
        rd, rs1, rs2 = operands
        word_type!(rd)
        type = rd[:type]
        assign(rd, "ir_SUB_#{ir_type(type)}(#{value(rs1, type)}, #{value(rs2, type)})")

      when :eq
        dst, lhs, rhs = operands
        assign(dst, "ir_EQ(#{value(lhs)}, #{value(rhs, lhs[:type])})")

      when :ne
        dst, lhs, rhs = operands
        assign(dst, "ir_NE(#{value(lhs)}, #{value(rhs, lhs[:type])})")

      when :select
        dst, condition, if_true, if_false = operands
        word_type!(dst)
        type = dst[:type]
        assign(dst, "ir_COND_#{ir_type(type)}(#{value(condition)}, #{value(if_true, type)}, #{value(if_false, type)})")

      when :branch
        target = operands[0]
        word_type!(target)
        @emitter.emit_line("ir_STORE(#{pc_address}, #{value(target)});")

      when :writeReg
        reg, src = operands
        regfile, index = register(reg)
        store = "ir_STORE(#{register_address(regfile, index)}, #{value(src)});"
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

      else
        raise "operation #{operation[:name]} is not supported"
      end
    end

    private

    def scalar_type!(operand)
      return if operand[:type] == :b1 && operand[:regset].nil?

      word_type!(operand)
    end

    def word_type!(operand)
      if %i[b32 u32 s32].include?(operand[:type]) && operand[:regset].nil?
        return
      end

      raise "expected b32/u32/s32 value, got #{operand.inspect}"
    end

    def ir_type(type)
      type == :s32 ? 'I32' : 'U32'
    end

    def variable(operand)
      scalar_type!(operand)
      name = operand[:name]
      if @variables[name] == operand[:type]
        return name
      end

      raise "undeclared variable or mismatched type: #{name}"
    end

    def value(operand, type = operand[:type])
      if operand[:type] == :iconst
        cpp_type = type == :s32 ? 'int32_t' : 'uint32_t'
        return "ir_CONST_#{ir_type(type)}(static_cast<#{cpp_type}>(#{operand[:value]}))"
      end

      if operand[:name] == @pc_name
        return "ir_LOAD_#{ir_type(type)}(#{pc_address})"
      elsif @mapping.key?(operand[:name]) && operand[:regset].nil? &&
         %i[b32 u32 s32].include?(operand[:type])
        cpp_type = type == :s32 ? 'int32_t' : 'uint32_t'
        return "ir_CONST_#{ir_type(type)}(static_cast<#{cpp_type}>(#{@mapping[operand[:name]]}))"
      end

      name = variable(operand)
      if !@assigned[name]
        raise "read of uninitialized variable #{name}"
      end

      ir_type(type) == ir_type(operand[:type]) ? name : "ir_BITCAST_#{ir_type(type)}(#{name})"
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
