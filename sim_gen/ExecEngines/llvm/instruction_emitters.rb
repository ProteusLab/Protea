# frozen_string_literal: true

require 'Utility/gen_emitter'
require 'Utility/type'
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

      def decoded_field_widths(instruction)
        fields = instruction.fetch(:fields).to_h do |field|
          [field.fetch(:value).fetch(:name), field.fetch(:from) - field.fetch(:to) + 1]
        end
        instruction.fetch(:operand_map, {}).each_with_object({}) do |(name, scope), widths|
          assignments = scope.fetch(:tree).reject { |node| node.fetch(:name) == :new_var }
          next unless assignments.size == 1 && assignments.first.fetch(:name) == :let

          dst, src = assignments.first.fetch(:oprnds)
          field_width = fields[src[:name]]
          next unless dst[:name] == name && field_width
          next if Utility.get_type(dst.fetch(:type)).bitsize < field_width

          widths[name] = field_width
        end
      end

      def generate_source(instructions, registers, memory_widths)
        register_widths = registers.to_h { |reg| [reg.fetch(:name), reg.fetch(:bits)] }
        bodies = Utility::GenEmitter.new
        entries = Utility::GenEmitter.new
        entries.increase_indent
        instructions.each do |instruction|
          tree = instruction.fetch(:code).fetch(:tree)
          next if tree.empty?

          body = Utility::GenEmitter.new
          body.increase_indent
          operand_slots = instruction.fetch(:operand_list).each_with_index.to_h
          unsupported_reason = CodeGen::LLVMGenerator.new(
            body, operand_slots, register_widths, memory_widths,
            operand_field_widths: decoded_field_widths(instruction)
          ).generate(tree)
          next if unsupported_reason
          next if body.code.empty?

          opcode = instruction.fetch(:name).to_s.upcase
          bodies.emit_line("void emit#{opcode}(EmitContext &ctx, const isa::Instruction &insn) {")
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
