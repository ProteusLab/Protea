# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'Utility/helper_cpp'
require 'sim_gen/CPUState/cpu_state'
require 'code_gen/llvm_gen'
require_relative 'runtime_functions'
require_relative 'instruction_emitters'

module SimGen
  module LLVMJIT
    module_function

    def generate_files(input_ir)
      registers = Helper.register_accessors(input_ir.fetch(:regfiles))
      instructions = input_ir.fetch(:instructions)
      memory = Helper.memory_accessors(instructions)
      interfaces = Helper.terminating_interfaces(input_ir.fetch(:interface_functions))
      runtime = Helper.emitter_runtime(registers, memory, interfaces)
      {
        'llvmJit/llvm_runtime_symbols.hh' => Header.generate_runtime_symbols(registers, memory, interfaces),
        'llvmJit/llvm_runtime_functions.hh' => RuntimeFunctionsHeader.generate(registers, memory, interfaces),
        'llvmJit/llvm_runtime_symbols.cc' => TranslationUnit.generate_runtime_symbols(registers, memory, interfaces),
        'llvmJit/llvm_instruction_emitters.hh' => InstructionEmitters.generate_header,
        'llvmJit/llvm_instruction_emitters.cc' => InstructionEmitters.generate_source(instructions, runtime)
      }
    end

    module Helper
      module_function

      def register_accessors(regfiles)
        registers = regfiles.filter_map do |regfile|
          name = regfile.fetch(:name)
          regs = regfile.fetch(:regs)
          pc_count = regs.count { |reg| reg.fetch(:attrs).include?(:pc) }
          next if pc_count == regs.size
          if pc_count.positive?
            raise "Register file #{name} mixes the program counter with indexed registers"
          end

          sizes = regs.map { |reg| reg.fetch(:size) }.uniq
          raise "Register file #{name} must have one register width" unless sizes.size == 1

          zero_indices = regs.each_index.select { |index| regs[index].fetch(:attrs).include?(:zero) }
          accessor(name, sizes.first).merge(index_bits: 32, zero_indices: zero_indices)
        end

        # CPUState exposes the register marked :pc as getPC/setPC.
        pc = CPUState::Helper.find_pc_reg(regfiles)
        registers << accessor(:PC, pc.fetch(:size))
      end

      def accessor(name, bits)
        { name: name, bits: bits, load: "load#{name}", store: "store#{name}" }
      end

      def memory_accessors(instructions)
        widths = instructions.flat_map do |instruction|
          instruction.fetch(:code).fetch(:tree).filter_map do |node|
            CodeGen::LLVMGenerator.memory_operands(node)&.first
          end
        end.map { |operand| Utility.get_type(operand.fetch(:type)).bitsize }

        (widths.uniq.sort & [8, 16, 32, 64]).map do |bits|
          accessor("Memory#{bits}", bits).merge(
            type: Utility::HelperCpp.gen_type(bits)
          )
        end
      end

      def terminating_interfaces(functions)
        functions.filter_map do |function|
          next unless function.fetch(:argument_types).empty? && function.fetch(:return_types).empty?

          name = function.fetch(:name)
          # sysCall is recognized by the ISA generator as a block terminator.
          next unless name == :sysCall

          suffix = name.to_s.sub(/\A./, &:upcase)
          { name: name, symbol: "protea_#{name}", constant: "k#{suffix}Symbol" }
        end
      end

      def emitter_runtime(registers, memory, interfaces)
        supported_registers = registers.select { |register| [32, 64].include?(register.fetch(:bits)) }
        indexed = indexed_registers(supported_registers)
        pc = supported_registers.find { |register| !register[:index_bits] }
        {
          registers: indexed.to_h { |register| [register.fetch(:name), register] },
          pc_bits: pc&.fetch(:bits),
          memory: memory.to_h { |access| [access.fetch(:bits), access] },
          callbacks: interfaces.to_h { |interface| [interface.fetch(:name), interface.fetch(:name)] }
        }
      end

      def indexed_registers(registers)
        registers.select { |register| register[:index_bits] }
      end
    end

    module Header
      module_function

      def generate_runtime_symbols(registers, memory, callbacks)
        emitter = Utility::GenEmitter.new
        Helper.indexed_registers(registers).each do |register|
          name = register.fetch(:name)
          emitter.emit_line(%(inline constexpr char k#{name}DataSymbol[] = "protea_data_#{name}";))
        end
        memory.each do |access|
          name = access.fetch(:name)
          emitter.emit_line(%(inline constexpr char kRead#{name}Symbol[] = "protea_read_#{name}";))
          emitter.emit_line(%(inline constexpr char kWrite#{name}Symbol[] = "protea_write_#{name}";))
        end
        callbacks.each do |callback|
          emitter.emit_line(%(inline constexpr char #{callback.fetch(:constant)}[] = "#{callback.fetch(:symbol)}";))
        end

        <<~CPP
          #pragma once

          namespace llvm {
          class Error;
          namespace orc {
          class LLJIT;
          } // namespace orc
          } // namespace llvm

          namespace prot::engine {

          #{emitter}

          llvm::Error registerRuntimeSymbols(llvm::orc::LLJIT &jit);

          } // namespace prot::engine
        CPP
      end
    end

    module TranslationUnit
      module_function

      def generate_memory_accessors(emitter, access)
        name = access.fetch(:name)
        value_type = access.fetch(:type)
        emitter.emit_line("std::uint64_t read#{name}(state::CPU *cpu, isa::Addr address) {")
        emitter.increase_indent
        emitter.emit_line("return cpu->m_memory->read<#{value_type}>(address);")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void write#{name}(state::CPU *cpu, isa::Addr address, std::uint64_t value) {")
        emitter.increase_indent
        emitter.emit_line("cpu->m_memory->write<#{value_type}>(address, static_cast<#{value_type}>(value));")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate_symbols(registers, memory, callbacks)
        emitter = Utility::GenEmitter.new
        emitter.increase_indent
        registers.each do |register|
          name = register.fetch(:name)
          emitter.emit_line("symbols[jit.mangleAndIntern(k#{name}DataSymbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&data#{name}), flags};")
        end
        memory.each do |access|
          name = access.fetch(:name)
          emitter.emit_line("symbols[jit.mangleAndIntern(kRead#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&read#{name}), flags};")
          emitter.emit_line("symbols[jit.mangleAndIntern(kWrite#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&write#{name}), flags};")
        end
        callbacks.each do |callback|
          emitter.emit_line("symbols[jit.mangleAndIntern(#{callback.fetch(:constant)})] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&#{callback.fetch(:name)}), flags};")
        end
        emitter.emit_blank_line
        emitter.to_s
      end

      def generate_runtime_symbols(registers, memory, callbacks)
        indexed = Helper.indexed_registers(registers)
        accessors = Utility::GenEmitter.new
        indexed.each do |register|
          name = register.fetch(:name)
          accessors.emit_line("void *data#{name}(state::CPU *cpu) noexcept {")
          accessors.increase_indent
          accessors.emit_line("return cpu->m_#{name}.data();")
          accessors.decrease_indent
          accessors.emit_line('}')
          accessors.emit_blank_line
        end
        memory.each do |access|
          generate_memory_accessors(accessors, access)
        end
        callbacks.each do |callback|
          name = callback.fetch(:name)
          accessors.emit_line("void #{name}(state::CPU *cpu) {")
          accessors.increase_indent
          accessors.emit_line("cpu->#{name}();")
          accessors.decrease_indent
          accessors.emit_line('}')
          accessors.emit_blank_line
        end
        symbols = generate_symbols(indexed, memory, callbacks)

        <<~CPP
          #include "llvm_runtime_symbols.hh"

          #include "cpu_state.hh"

          #include <llvm/ExecutionEngine/Orc/Core.h>
          #include <llvm/ExecutionEngine/Orc/LLJIT.h>

          #include <cstdint>
          #include <utility>

          namespace prot::engine {
          namespace {

          #{accessors}
          } // namespace

          llvm::Error registerRuntimeSymbols(llvm::orc::LLJIT &jit) {
            llvm::orc::SymbolMap symbols;
            constexpr auto flags = llvm::JITSymbolFlags::Exported | llvm::JITSymbolFlags::Callable;
          #{symbols}  return jit.getMainJITDylib().define(llvm::orc::absoluteSymbols(std::move(symbols)));
          }

          } // namespace prot::engine
        CPP
      end
    end
  end
end
