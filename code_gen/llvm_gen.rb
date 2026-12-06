# frozen_string_literal: true

require 'Utility/type'

module CodeGen
  # Lowers the straight-line semantics of one ProteaIR instruction to IRBuilder calls.
  class LLVMGenerator
    class UnsupportedOperation < StandardError; end
    private_constant :UnsupportedOperation

    def initialize(emitter, operand_slots, register_widths, memory_widths = [], operand_field_widths: {})
      @emitter = emitter
      @operand_slots = operand_slots
      @register_widths = register_widths
      @memory_widths = memory_widths
      @operand_field_widths = operand_field_widths
      @values = {}
      @next_value = 0
    end

    def generate(tree)
      tree.each do |node|
        generate_statement(node)
      rescue UnsupportedOperation => error
        return "#{node.fetch(:name)}: #{error.message}"
      end
      nil
    end

    private

    def width(operand)
      type(operand).bitsize
    end

    def type(operand)
      Utility.get_type(operand.fetch(:type))
    end

    def constant(bits, value)
      raise UnsupportedOperation, "constant width #{bits} is unsupported" unless (1..64).cover?(bits)

      "ctx.builder.getIntN(#{bits}, #{value % (1 << bits)}ULL)"
    end

    def value(operand, bits = width(operand))
      return constant(bits, operand.fetch(:value)) if operand[:value].is_a?(Integer)
      unless width(operand) == bits
        raise UnsupportedOperation, "expected #{bits} bits for #{operand[:name]}, got #{width(operand)}"
      end

      name = operand[:name]
      return @values.fetch(name) if @values.key?(name)
      if name == :pc && !operand[:regset] && supported_register_width?(:PC, bits)
        return 'ctx.pc'
      end
      if @operand_slots.key?(name) && !operand[:regset] && (1..64).cover?(bits)
        return "ctx.builder.getIntN(#{bits}, insn.operand#{@operand_slots.fetch(name)})"
      end

      raise UnsupportedOperation, "cannot resolve value #{name.inspect}"
    end

    def supported_register_width?(name, bits)
      [32, 64].include?(bits) && @register_widths[name] == bits
    end

    def indexed_register(operand)
      name = operand[:regset]
      bits = width(operand)
      # Use the generated runtime ABI for the register file.
      unless supported_register_width?(name, bits)
        raise UnsupportedOperation, "unsupported #{bits}-bit access to register file #{name.inspect}"
      end
      unless @operand_slots.key?(operand[:name])
        raise UnsupportedOperation, "register index #{operand[:name].inspect} is not a decoded operand"
      end

      [name, bits, "ctx.builder.getInt32(insn.operand#{@operand_slots.fetch(operand.fetch(:name))})"]
    end

    def bind(operand, expression)
      if operand[:regset] || @operand_slots.key?(operand[:name])
        raise UnsupportedOperation, "cannot assign to #{operand[:name].inspect} as a local"
      end

      @values[operand.fetch(:name)] = expression
    end

    def assign(operand, expression)
      local = "value#{@next_value}"
      bind(operand, local)
      @next_value += 1
      @emitter.emit_line("auto *#{local} = #{expression};")
    end

    def binary_operation(operation, builder_method)
      dst, lhs, rhs = operation.fetch(:oprnds)
      bits = width(dst)
      assign(dst, "ctx.builder.#{builder_method}(#{value(lhs, bits)}, #{value(rhs, bits)})")
    end

    def shift_operation(operation, builder_method)
      dst, _, amount = operation.fetch(:oprnds)
      bits = width(dst)
      literal = amount[:value]
      field_width = @operand_field_widths[amount[:name]]
      safe = if literal.is_a?(Integer)
               (0...bits).cover?(literal)
             else
               field_width && (1 << field_width) <= bits
             end
      raise UnsupportedOperation, "shift count is not guaranteed to be below #{bits}" unless safe

      binary_operation(operation, builder_method)
    end

    def comparison_operation(operation, predicate, ordered: false)
      dst, lhs, rhs = operation.fetch(:oprnds)
      raise UnsupportedOperation, 'comparison result must have width 1' unless width(dst) == 1

      if ordered
        signed = type(lhs).typeof == :s &&
                 (rhs[:value].is_a?(Integer) || type(rhs).typeof == :s)
        predicate = "#{signed ? 'S' : 'U'}#{predicate}"
      end
      bits = width(lhs)
      assign(dst, "ctx.builder.CreateICmp#{predicate}(#{value(lhs, bits)}, #{value(rhs, bits)})")
    end

    def generate_cast(dst, src)
      bits = width(dst)
      raise UnsupportedOperation, "cast result width #{bits} is unsupported" unless (1..64).cover?(bits)
      if width(src) == bits || src[:value].is_a?(Integer)
        bind(dst, value(src, bits))
      else
        sign_extend = Utility.sign_extend_cast?(dst.fetch(:type), src.fetch(:type))
        assign(dst, "ctx.builder.CreateIntCast(#{value(src)}, ctx.builder.getIntNTy(#{bits}), #{sign_extend})")
      end
    end

    def cpu_read_reg(dst, src)
      name, bits, index = indexed_register(src)
      raise UnsupportedOperation, "read result must have width #{bits}" unless width(dst) == bits

      "ctx.runtimeFunctions.load#{name}(#{index})"
    end

    def cpu_write_reg(dst, src)
      name, bits, index = indexed_register(dst)
      stored = if !src[:value].is_a?(Integer) && width(src) > bits
                 "ctx.builder.CreateTrunc(#{value(src)}, ctx.builder.getIntNTy(#{bits}))"
               else
                 value(src, bits)
               end
      "ctx.runtimeFunctions.store#{name}(#{index}, #{stored})"
    end

    def memory_width(operand)
      bits = width(operand)
      raise UnsupportedOperation, "unsupported #{bits}-bit memory access" unless @memory_widths.include?(bits)

      bits
    end

    def generate_extract(dst, src, high, low)
      high_bit = high.fetch(:value)
      low_bit = low.fetch(:value)
      source_width = width(src)
      result_width = width(dst)
      unless high_bit.is_a?(Integer) && low_bit.is_a?(Integer) &&
             0 <= low_bit && low_bit <= high_bit && high_bit < source_width &&
             high_bit - low_bit + 1 == result_width
        raise UnsupportedOperation, 'invalid bit extraction range'
      end

      expression = value(src)
      if low_bit.positive?
        expression = "ctx.builder.CreateLShr(#{expression}, #{constant(source_width, low_bit)})"
      end
      assign(dst, "ctx.builder.CreateTruncOrBitCast(#{expression}, ctx.builder.getIntNTy(#{result_width}))")
    end

    def generate_statement(operation)
      dst, lhs, rhs, alternative = operation.fetch(:oprnds)
      case operation.fetch(:name)
      when :add
        binary_operation(operation, 'CreateAdd')
      when :sub
        binary_operation(operation, 'CreateSub')
      when :mul
        binary_operation(operation, 'CreateMul')
      when :shr
        shift_operation(operation, type(lhs).typeof == :s ? 'CreateAShr' : 'CreateLShr')
      when :shl
        shift_operation(operation, 'CreateShl')
      when :and
        binary_operation(operation, 'CreateAnd')
      when :or
        binary_operation(operation, 'CreateOr')
      when :xor
        binary_operation(operation, 'CreateXor')
      when :lt
        comparison_operation(operation, 'LT', ordered: true)
      when :gt
        comparison_operation(operation, 'GT', ordered: true)
      when :le
        comparison_operation(operation, 'LE', ordered: true)
      when :ge
        comparison_operation(operation, 'GE', ordered: true)
      when :eq
        comparison_operation(operation, 'EQ')
      when :ne
        comparison_operation(operation, 'NE')
      when :let
        bind(dst, value(lhs, width(dst)))
      when :new_var
        # A local is materialized by its assignment.
      when :cast
        generate_cast(dst, lhs)
      when :readReg
        assign(dst, cpu_read_reg(dst, lhs))
      when :writeReg
        @emitter.emit_line("#{cpu_write_reg(dst, lhs)};")
      when :readMem
        assign(dst, "ctx.runtimeFunctions.loadMemory#{memory_width(dst)}(#{value(lhs)})")
      when :writeMem
        @emitter.emit_line("ctx.runtimeFunctions.storeMemory#{memory_width(lhs)}(#{value(dst)}, #{value(lhs)});")
      when :extract
        generate_extract(dst, lhs, rhs, alternative)
      when :branch
        bits = width(dst)
        unless supported_register_width?(:PC, bits)
          raise UnsupportedOperation, "branch address width #{bits} does not match the runtime PC"
        end

        @emitter.emit_line("ctx.nextPc = #{value(dst, bits)};")
      when :select
        bits = width(dst)
        assign(dst, "ctx.builder.CreateSelect(#{value(lhs, 1)}, #{value(rhs, bits)}, #{value(alternative, bits)})")
      else
        raise UnsupportedOperation, 'operation has no LLVM lowering'
      end
    end
  end
end
