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
      accessors = registers + memory
      interfaces = Helper.terminating_interfaces(input_ir.fetch(:interface_functions))
      runtime = Helper.emitter_runtime(registers, memory, interfaces)
      callbacks = [{ name: :increaseICount, symbol: 'protea_increase_icount',
                     constant: 'kIncreaseICountSymbol' }] + interfaces
      {
        'llvmJit/llvm_runtime_symbols.hh' => Header.generate_runtime_symbols(accessors, callbacks),
        'llvmJit/llvm_runtime_functions.hh' => RuntimeFunctionsHeader.generate(accessors, callbacks),
        'llvmJit/llvm_runtime_symbols.cc' => TranslationUnit.generate_runtime_symbols(accessors, callbacks),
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

          register_accessor(name, sizes.first, indexed: true)
        end

        # CPUState exposes the register marked :pc as getPC/setPC.
        pc = CPUState::Helper.find_pc_reg(regfiles)
        registers << register_accessor(:PC, pc.fetch(:size), indexed: false)
      end

      def register_accessor(name, bits, indexed:)
        type = Utility::HelperCpp.gen_type(bits)
        index_bits = indexed ? 32 : nil
        accessor(name, bits).merge(
          type: type, abi_type: type, index_bits: index_bits,
          index_type: index_bits && "std::uint#{index_bits}_t"
        )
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
            type: Utility::HelperCpp.gen_type(bits),
            abi_type: 'std::uint64_t', index_type: 'isa::Addr', memory: true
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
        indexed = supported_registers.select { |register| register.fetch(:index_bits) }
        pc = supported_registers.find { |register| !register.fetch(:index_bits) }
        {
          registers: indexed.to_h { |register| [register.fetch(:name), register] },
          pc_bits: pc&.fetch(:bits),
          memory: memory.to_h { |access| [access.fetch(:bits), access] },
          callbacks: interfaces.to_h { |interface| [interface.fetch(:name), interface.fetch(:name)] }
        }
      end
    end

    module Header
      module_function

      def generate_runtime_symbols(accessors, callbacks)
        emitter = Utility::GenEmitter.new
        accessors.each do |access|
          name = access.fetch(:name)
          emitter.emit_line(%(inline constexpr char kRead#{name}Symbol[] = "protea_read_#{name}";))
          emitter.emit_line(%(inline constexpr char kWrite#{name}Symbol[] = "protea_write_#{name}";))
        end
        emitter.emit_blank_line unless accessors.empty?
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

      def generate_accessors(emitter, access)
        name = access.fetch(:name)
        value_type = access.fetch(:type)
        abi_type = access.fetch(:abi_type)
        index_type = access.fetch(:index_type)
        index_param = index_type ? ", #{index_type} index" : ''
        if access[:memory]
          read = "cpu->m_memory->read<#{value_type}>(index)"
          write = "cpu->m_memory->write<#{value_type}>(index, static_cast<#{value_type}>(value))"
        elsif index_type
          read = "cpu->get#{name}<#{value_type}>(index)"
          write = "cpu->set#{name}(index, value)"
        else
          read = "cpu->get#{name}()"
          write = "cpu->set#{name}(value)"
        end

        emitter.emit_line("#{abi_type} read#{name}(state::CPU *cpu#{index_param}) {")
        emitter.increase_indent
        emitter.emit_line("return #{read};")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void write#{name}(state::CPU *cpu#{index_param}, #{abi_type} value) {")
        emitter.increase_indent
        emitter.emit_line("#{write};")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate_symbols(accessors, callbacks)
        emitter = Utility::GenEmitter.new
        emitter.increase_indent
        accessors.each do |access|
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

      def generate_runtime_symbols(entries, callbacks)
        accessors = Utility::GenEmitter.new
        entries.each do |access|
          generate_accessors(accessors, access)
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
        symbols = generate_symbols(entries, callbacks)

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
