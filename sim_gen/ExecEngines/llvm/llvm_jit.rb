# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'Utility/helper_cpp'
require 'sim_gen/CPUState/cpu_state'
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
      {
        'llvmJit/llvm_runtime_symbols.hh' => Header.generate_runtime_symbols(accessors),
        'llvmJit/llvm_runtime_functions.hh' => RuntimeFunctionsHeader.generate(accessors),
        'llvmJit/llvm_runtime_symbols.cc' => TranslationUnit.generate_runtime_symbols(accessors),
        'llvmJit/llvm_instruction_emitters.hh' => InstructionEmitters.generate_header,
        'llvmJit/llvm_instruction_emitters.cc' => InstructionEmitters.generate_source(
          instructions, registers, memory.map { |access| access.fetch(:bits) }
        )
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
        { name: name, bits: bits, type: type, abi_type: type,
          index_type: indexed ? 'std::uint32_t' : nil }
      end

      def memory_accessors(instructions)
        widths = instructions.flat_map do |instruction|
          instruction.fetch(:code).fetch(:tree).filter_map do |node|
            case node.fetch(:name)
              when :readMem then node.fetch(:oprnds).fetch(0)
              when :writeMem then node.fetch(:oprnds).fetch(1)
            end
          end
        end.map { |operand| Utility.get_type(operand.fetch(:type)).bitsize }

        (widths.uniq.sort & [8, 16, 32, 64]).map do |bits|
          { name: "Memory#{bits}", bits: bits, type: Utility::HelperCpp.gen_type(bits),
            abi_type: 'std::uint64_t', index_type: 'isa::Addr', memory: true }
        end
      end
    end

    module Header
      module_function

      def generate_runtime_symbols(accessors)
        emitter = Utility::GenEmitter.new
        accessors.each do |access|
          name = access.fetch(:name)
          emitter.emit_line(%(inline constexpr char kRead#{name}Symbol[] = "protea_read_#{name}";))
          emitter.emit_line(%(inline constexpr char kWrite#{name}Symbol[] = "protea_write_#{name}";))
        end
        declarations = accessors.empty? ? '' : "#{emitter}\n\n"

        <<~CPP
          #pragma once

          namespace llvm {
          class Error;
          namespace orc {
          class LLJIT;
          } // namespace orc
          } // namespace llvm

          namespace prot::engine {

          #{declarations}inline constexpr char kIncreaseICountSymbol[] = "protea_increase_icount";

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

      def generate_symbols(accessors)
        emitter = Utility::GenEmitter.new
        emitter.increase_indent
        accessors.each do |access|
          name = access.fetch(:name)
          emitter.emit_line("symbols[jit.mangleAndIntern(kRead#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&read#{name}), flags};")
          emitter.emit_line("symbols[jit.mangleAndIntern(kWrite#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&write#{name}), flags};")
        end
        emitter.emit_blank_line
        emitter.to_s
      end

      def generate_runtime_symbols(entries)
        accessors = Utility::GenEmitter.new
        entries.each do |access|
          generate_accessors(accessors, access)
        end
        accessors.emit_blank_line unless entries.empty?
        symbols = generate_symbols(entries)

        <<~CPP
          #include "llvm_runtime_symbols.hh"

          #include "cpu_state.hh"

          #include <llvm/ExecutionEngine/Orc/Core.h>
          #include <llvm/ExecutionEngine/Orc/LLJIT.h>

          #include <cstdint>
          #include <utility>

          namespace prot::engine {
          namespace {

          #{accessors}void increaseICount(state::CPU *cpu) {
            cpu->increaseICount();
          }

          } // namespace

          llvm::Error registerRuntimeSymbols(llvm::orc::LLJIT &jit) {
            llvm::orc::SymbolMap symbols;
            constexpr auto flags = llvm::JITSymbolFlags::Exported | llvm::JITSymbolFlags::Callable;
            symbols[jit.mangleAndIntern(kIncreaseICountSymbol)] = {
                llvm::orc::ExecutorAddr::fromPtr(&increaseICount), flags};
          #{symbols}  return jit.getMainJITDylib().define(llvm::orc::absoluteSymbols(std::move(symbols)));
          }

          } // namespace prot::engine
        CPP
      end
    end
  end
end
