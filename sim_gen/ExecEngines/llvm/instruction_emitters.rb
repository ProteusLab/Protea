# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'code_gen/llvm_gen'

module SimGen
  module LLVMJIT
    module InstructionEmitters
      module_function

      def generate_header
        <<~CPP
          #pragma once

          #include <cstddef>
          #include "isa.hh"

          namespace prot::engine {

          struct EmitContext;
          using InstructionEmitter = void (*)(EmitContext &, const isa::Instruction &);
          [[nodiscard]] InstructionEmitter findEmitter(isa::Opcode opcode);

          } // namespace prot::engine
        CPP
      end

      def generate_source(instructions, runtime)
        bodies = Utility::GenEmitter.new
        entries = Utility::GenEmitter.new
        entries.increase_indent
        instructions.each do |instruction|
          name = instruction.fetch(:name)
          tree = instruction.fetch(:code).fetch(:tree)

          body = Utility::GenEmitter.new
          body.increase_indent
          operand_slots = instruction.fetch(:operand_list).each_with_index.to_h
          unsupported_reason = CodeGen::LLVMGenerator.new(body, operand_slots, runtime).generate(tree)
          next if unsupported_reason

          opcode = name.to_s.upcase
          bodies.emit_line("void emit#{opcode}([[maybe_unused]] EmitContext &ctx,")
          bodies.emit_line('    [[maybe_unused]] const isa::Instruction &insn) {')
          bodies.concat(body)
          bodies.emit_line('}')
          bodies.emit_blank_line
          entries.emit_line("table[static_cast<std::size_t>(isa::Opcode::k#{opcode})] = &emit#{opcode};")
        end

        <<~CPP
          #include "llvm_instruction_emitters.hh"
          #include "emitContext.hh"

          #include <array>

          namespace prot::engine {
          namespace {

          #{bodies}
          constexpr auto kInstructionEmitters = [] {
            std::array<InstructionEmitter, #{instructions.size}> table{};
          #{entries}
            return table;
          }();

          } // namespace

          InstructionEmitter findEmitter(isa::Opcode opcode) {
            const auto index = static_cast<std::size_t>(opcode);
            return index < kInstructionEmitters.size() ? kInstructionEmitters[index] : nullptr;
          }

          } // namespace prot::engine
        CPP
      end
    end
  end
end
