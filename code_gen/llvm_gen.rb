# frozen_string_literal: true

require 'Utility/type'

module CodeGen
  # Lowers the straight-line semantics of one ProteaIR instruction to IRBuilder calls.
  class LLVMGenerator
    class UnsupportedOperation < StandardError; end
    private_constant :UnsupportedOperation

    def self.memory_operands(node)
      case node.fetch(:name)
      when :readMem
        value, address = node.fetch(:oprnds)
        [value, address]
      when :writeMem
        address, value = node.fetch(:oprnds)
        [value, address]
      end
    end

    def initialize(emitter, operand_slots, runtime)
      @emitter = emitter
      @operand_slots = operand_slots
      @runtime = runtime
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
      if name == :pc && !operand[:regset] && @runtime.fetch(:pc_bits) == bits
        return 'ctx.pc'
      end
      if @operand_slots.key?(name) && !operand[:regset] && (1..64).cover?(bits)
        return "ctx.builder.getIntN(#{bits}, insn.operand#{@operand_slots.fetch(name)})"
      end

      raise UnsupportedOperation, "cannot resolve value #{name.inspect}"
    end

    def indexed_register(operand)
      name = operand[:regset]
      bits = width(operand)
      register = @runtime.fetch(:registers)[name]
      unless register && register.fetch(:bits) == bits
        raise UnsupportedOperation, "unsupported #{bits}-bit access to register file #{name.inspect}"
      end
      unless @operand_slots.key?(operand[:name])
        raise UnsupportedOperation, "register index #{operand[:name].inspect} is not a decoded operand"
      end

      slot = @operand_slots.fetch(operand.fetch(:name))
      [register, "ctx.builder.getInt#{register.fetch(:index_bits)}(insn.operand#{slot})"]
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

    def signed_operation?(lhs, rhs)
      type(lhs).typeof == :s && (rhs[:value].is_a?(Integer) || type(rhs).typeof == :s)
    end

    def comparison_operation(operation, predicate, ordered: false)
      dst, lhs, rhs = operation.fetch(:oprnds)
      raise UnsupportedOperation, 'comparison result must have width 1' unless width(dst) == 1

      if ordered
        predicate = "#{signed_operation?(lhs, rhs) ? 'S' : 'U'}#{predicate}"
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
      register, index = indexed_register(src)
      bits = register.fetch(:bits)
      raise UnsupportedOperation, "read result must have width #{bits}" unless width(dst) == bits

      "ctx.runtimeFunctions.#{register.fetch(:load)}(#{index})"
    end

    def cpu_write_reg(dst, src)
      register, index = indexed_register(dst)
      bits = register.fetch(:bits)
      stored = if !src[:value].is_a?(Integer) && width(src) > bits
                 "ctx.builder.CreateTrunc(#{value(src)}, ctx.builder.getIntNTy(#{bits}))"
               else
                 value(src, bits)
               end
      "ctx.runtimeFunctions.#{register.fetch(:store)}(#{index}, #{stored})"
    end

    def generate_memory_access(operation)
      data, address = self.class.memory_operands(operation)
      bits = width(data)
      access = @runtime.fetch(:memory)[bits]
      raise UnsupportedOperation, "unsupported #{bits}-bit memory access" unless access

      if operation.fetch(:name) == :readMem
        assign(data, "ctx.runtimeFunctions.#{access.fetch(:load)}(#{value(address)})")
      else
        @emitter.emit_line("ctx.runtimeFunctions.#{access.fetch(:store)}(#{value(address)}, #{value(data)});")
      end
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

    def generate_interface_call(operation)
      callback = @runtime.fetch(:callbacks)[operation.fetch(:name)]
      raise UnsupportedOperation, 'operation has no LLVM lowering' unless callback
      unless operation.fetch(:oprnds).empty?
        raise UnsupportedOperation, 'expected a CPU interface without operands'
      end

      @emitter.emit_line("ctx.runtimeFunctions.#{callback}();")
    end

    def generate_statement(operation)
      operands = operation.fetch(:oprnds)
      dst, lhs, rhs, alternative = operands
      case operation.fetch(:name)
      when :add
        binary_operation(operation, 'CreateAdd')
      when :sub
        binary_operation(operation, 'CreateSub')
      when :mul
        binary_operation(operation, 'CreateMul')
      when :div
        binary_operation(operation, signed_operation?(lhs, rhs) ? 'CreateSDiv' : 'CreateUDiv')
      when :rem
        binary_operation(operation, signed_operation?(lhs, rhs) ? 'CreateSRem' : 'CreateURem')
      when :shr
        binary_operation(operation, type(lhs).typeof == :s ? 'CreateAShr' : 'CreateLShr')
      when :shl
        binary_operation(operation, 'CreateShl')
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
      when :readMem, :writeMem
        generate_memory_access(operation)
      when :extract
        generate_extract(dst, lhs, rhs, alternative)
      when :branch
        bits = width(dst)
        unless @runtime.fetch(:pc_bits) == bits
          raise UnsupportedOperation, "branch address width #{bits} does not match the runtime PC"
        end

        @emitter.emit_line("ctx.nextPc = #{value(dst, bits)};")
      when :select
        bits = width(dst)
        assign(dst, "ctx.builder.CreateSelect(#{value(lhs, 1)}, #{value(rhs, bits)}, #{value(alternative, bits)})")
      else
        generate_interface_call(operation)
      end
    end
  end
end
