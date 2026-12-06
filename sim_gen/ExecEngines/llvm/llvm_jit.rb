# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'Utility/helper_cpp'

module SimGen
  module LLVMJIT
    module_function

    def generate_files(input_ir)
      register_types = Helper.indexed_register_types(input_ir.fetch(:regfiles))
      {
        'runtime_symbols.hh' => Header.generate_runtime_symbols(register_types),
        'llvm_runtime_symbols.cc' => TranslationUnit.generate_runtime_symbols(register_types)
      }
    end

    module Helper
      module_function

      def indexed_register_types(regfiles)
        regfiles.each_with_object({}) do |regfile, types|
          name = regfile.fetch(:name)
          regs = regfile.fetch(:regs)
          pc_count = regs.count { |reg| reg.fetch(:attrs).include?(:pc) }
          # CPUState exposes the program counter separately through getPC/setPC.
          next if pc_count == regs.size
          if pc_count.positive?
            raise "Register file #{name} mixes the program counter with indexed registers"
          end

          sizes = regs.map { |reg| reg.fetch(:size) }.uniq
          raise "Register file #{name} must have one register width" unless sizes.size == 1

          types[name] = Utility::HelperCpp.gen_type(sizes.first)
        end
      end
    end

    module Header
      module_function

      def generate_runtime_symbols(register_types)
        emitter = Utility::GenEmitter.new
        register_types.each_key do |name|
          emitter.emit_line(%(inline constexpr char kRead#{name}Symbol[] = "protea_read_#{name}";))
          emitter.emit_line(%(inline constexpr char kWrite#{name}Symbol[] = "protea_write_#{name}";))
        end
        declarations = register_types.empty? ? '' : "#{emitter}\n\n"

        <<~CPP
          #pragma once

          namespace llvm {
          class Error;
          namespace orc {
          class LLJIT;
          } // namespace orc
          } // namespace llvm

          namespace prot::engine {

          #{declarations}llvm::Error registerRuntimeSymbols(llvm::orc::LLJIT &jit);

          } // namespace prot::engine
        CPP
      end
    end

    module TranslationUnit
      module_function

      def generate_register_accessors(emitter, name, reg_type)
        emitter.emit_line("#{reg_type} read#{name}(state::CPU *cpu, std::uint32_t reg) {")
        emitter.increase_indent
        emitter.emit_line("return cpu->get#{name}<#{reg_type}>(reg);")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void write#{name}(state::CPU *cpu, std::uint32_t reg, #{reg_type} value) {")
        emitter.increase_indent
        emitter.emit_line("cpu->set#{name}(reg, value);")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate_register_symbols(register_types)
        return '' if register_types.empty?

        emitter = Utility::GenEmitter.new
        emitter.increase_indent
        emitter.emit_line('constexpr auto flags =')
        emitter.emit_line('    llvm::JITSymbolFlags::Exported | llvm::JITSymbolFlags::Callable;')
        register_types.each_key do |name|
          emitter.emit_line("symbols[jit.mangleAndIntern(kRead#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&read#{name}), flags};")
          emitter.emit_line("symbols[jit.mangleAndIntern(kWrite#{name}Symbol)] = {")
          emitter.emit_line("    llvm::orc::ExecutorAddr::fromPtr(&write#{name}), flags};")
        end
        emitter.emit_blank_line
        emitter.to_s
      end

      def generate_runtime_symbols(register_types)
        accessors = Utility::GenEmitter.new
        register_types.each do |name, reg_type|
          generate_register_accessors(accessors, name, reg_type)
        end
        accessors.emit_blank_line unless register_types.empty?
        symbols = generate_register_symbols(register_types)

        <<~CPP
          #include "runtime_symbols.hh"

          #include "cpu_state.hh"

          #include <llvm/ExecutionEngine/Orc/Core.h>
          #include <llvm/ExecutionEngine/Orc/LLJIT.h>

          #include <cstdint>
          #include <utility>

          namespace prot::engine {
          namespace {

          #{accessors}} // namespace

          llvm::Error registerRuntimeSymbols(llvm::orc::LLJIT &jit) {
            llvm::orc::SymbolMap symbols;
          #{symbols}  return jit.getMainJITDylib().define(llvm::orc::absoluteSymbols(std::move(symbols)));
          }

          } // namespace prot::engine
        CPP
      end
    end
  end
end
