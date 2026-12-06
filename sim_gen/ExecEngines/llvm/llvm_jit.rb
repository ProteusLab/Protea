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
      {
        'llvmJit/llvm_runtime_symbols.hh' => Header.generate_runtime_symbols(registers),
        'llvmJit/llvm_runtime_functions.hh' => RuntimeFunctionsHeader.generate(registers),
        'llvmJit/llvm_runtime_symbols.cc' => TranslationUnit.generate_runtime_symbols(registers),
        'llvmJit/llvm_instruction_emitters.hh' => InstructionEmitters.generate_header,
        'llvmJit/llvm_instruction_emitters.cc' => InstructionEmitters.generate_source(
          input_ir.fetch(:instructions), registers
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
        { name: name, bits: bits, type: Utility::HelperCpp.gen_type(bits), indexed: indexed }
      end
    end

    module Header
      module_function

      def generate_runtime_symbols(registers)
        emitter = Utility::GenEmitter.new
        registers.each do |register|
          name = register.fetch(:name)
          emitter.emit_line(%(inline constexpr char kRead#{name}Symbol[] = "protea_read_#{name}";))
          emitter.emit_line(%(inline constexpr char kWrite#{name}Symbol[] = "protea_write_#{name}";))
        end
        declarations = registers.empty? ? '' : "#{emitter}\n\n"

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

      def generate_register_accessors(emitter, register)
        name = register.fetch(:name)
        reg_type = register.fetch(:type)
        indexed = register.fetch(:indexed)
        index_param = indexed ? ', std::uint32_t reg' : ''
        read_type = indexed ? "<#{reg_type}>" : ''
        read_args = indexed ? 'reg' : ''
        write_args = indexed ? 'reg, value' : 'value'

        emitter.emit_line("#{reg_type} read#{name}(state::CPU *cpu#{index_param}) {")
        emitter.increase_indent
        emitter.emit_line("return cpu->get#{name}#{read_type}(#{read_args});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void write#{name}(state::CPU *cpu#{index_param}, #{reg_type} value) {")
        emitter.increase_indent
        emitter.emit_line("cpu->set#{name}(#{write_args});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate_register_symbols(registers)
        emitter = Utility::GenEmitter.new
        emitter.increase_indent
        registers.each do |register|
          name = register.fetch(:name)
          emitter.emit_line("symbols[jit.mangleAndIntern(kRead#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&read#{name}), flags};")
          emitter.emit_line("symbols[jit.mangleAndIntern(kWrite#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&write#{name}), flags};")
        end
        emitter.emit_blank_line
        emitter.to_s
      end

      def generate_runtime_symbols(registers)
        accessors = Utility::GenEmitter.new
        registers.each do |register|
          generate_register_accessors(accessors, register)
        end
        accessors.emit_blank_line unless registers.empty?
        symbols = generate_register_symbols(registers)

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
