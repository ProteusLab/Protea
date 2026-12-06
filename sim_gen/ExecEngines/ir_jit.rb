# frozen_string_literal: true

require 'code_gen/ir_gen'

module SimGen
  module IrJit
    module Header
      module_function

      def generate_ir_jit(input_ir)
        guard = "GENERATED_#{input_ir[:isa_name].upcase}_IR_JIT_HH_INCLUDED"

        "#ifndef #{guard}
#define #{guard}

#include \"base_jit.hh\"

#include <cstddef>
#include <unordered_map>

namespace prot::engine {

class IrJit final : public JitEngine {
public:
  IrJit() = default;
  IrJit(const IrJit &) = delete;
  IrJit &operator=(const IrJit &) = delete;
  IrJit(IrJit &&) = delete;
  IrJit &operator=(IrJit &&) = delete;
  ~IrJit() override;

private:
  JitFunction translate(const BBInfo &info) override;

  struct CompiledBlock {
    void *code{};
    std::size_t size{};
  };

  std::unordered_map<const BBInfo *, CompiledBlock> m_blocks;
};

} // namespace prot::engine

#endif // #{guard}
"
      end
    end

    module TranslationUnit
      module_function

      def generate_ir_jit(input_ir)
        instructions = input_ir[:instructions]

        functions = instructions.map do |instruction|
          CodeGen::IrGenerator.generate_function(instruction, input_ir[:regfiles])
        end.join("\n\n")

        supported_cases = instructions.map do |instruction|
          "  case isa::Opcode::k#{instruction[:name].to_s.upcase}: return true;"
        end.join("\n")

        branch_cases = instructions.select do |instruction|
          instruction[:code][:tree].any? { |node| node[:name] == :branch }
        end.map do |instruction|
          "  case isa::Opcode::k#{instruction[:name].to_s.upcase}: return true;"
        end.join("\n")

        emit_cases = instructions.map do |instruction|
          name = instruction[:name].to_s.upcase
          "  case isa::Opcode::k#{name}:\n    emit#{name}(ctx, cpu, insn);\n    return true;"
        end.join("\n")

        "#include \"ir_jit.hh\"

#include <ir.h>
#include <ir_builder.h>
#include <cstddef>
#include <cstdint>

namespace prot::engine {
namespace {

template <typename T>
uint32_t readMemory(CPU *cpu, uint32_t addr) noexcept {
  return cpu->m_memory->read<T>(addr);
}

template <typename T>
void writeMemory(CPU *cpu, uint32_t addr, uint32_t value) noexcept {
  cpu->m_memory->write(addr, static_cast<T>(value));
}

void callSysCall(CPU *cpu) noexcept {
  cpu->sysCall();
}

#{functions}

bool canEmitInstruction(isa::Opcode opcode) {
  switch (opcode) {
#{supported_cases}
  default: return false;
  }
}

bool emitInstruction(ir_ctx *ctx, ir_ref cpu, const isa::Instruction &insn) {
  switch (insn.m_opc) {
#{emit_cases}
  default: return false;
  }
}

bool isBranchInstruction(isa::Opcode opcode) {
  switch (opcode) {
#{branch_cases}
  default: return false;
  }
}
} // namespace

IrJit::~IrJit() {
  for (const auto &[info, block] : m_blocks) {
    if (block.code != nullptr) {
      ir_mem_unmap(block.code, block.size);
    }
  }
}

JitFunction IrJit::translate(const BBInfo &info) {
  auto [entry, isNew] = m_blocks.try_emplace(&info);
  auto &block = entry->second;
  if (!isNew) {
    return reinterpret_cast<JitFunction>(block.code);
  }

  if (info.insns.empty()) {
    return nullptr;
  }
    
  for (const auto &insn : info.insns) {
    if (!canEmitInstruction(insn.m_opc)) {
      return nullptr;
    }
  }

  ir_ctx context{};
  ir_ctx *ctx = &context;
  ir_init(ctx, IR_FUNCTION | IR_OPT_FOLDING, IR_CONSTS_LIMIT_MIN, IR_INSNS_LIMIT_MIN);
  ir_START();
  ctx->ret_type = IR_VOID;
  ir_ref cpu = ir_PARAM(IR_ADDR, \"cpu\", 1);
  ir_ref pcAddress = ir_ADD_A(cpu, ir_CONST_ADDR(offsetof(CPU, m_pc)));
  ir_ref countAddress = ir_ADD_A(cpu, ir_CONST_ADDR(offsetof(CPU, m_icount)));

  for (const auto &insn : info.insns) {
    ir_ref oldPC = ir_LOAD_U32(pcAddress);
    emitInstruction(ctx, cpu, insn);
    if (!isBranchInstruction(insn.m_opc)) {
      ir_STORE(pcAddress, ir_ADD_U32(oldPC, ir_CONST_U32(isa::getILen(insn.m_opc))));
    }
    ir_STORE(countAddress, ir_ADD_U64(ir_LOAD_U64(countAddress), ir_CONST_U64(1)));
  }
  ir_RETURN(IR_UNUSED);

  block.code = ir_jit_compile(ctx, 2, &block.size);
  ir_free(ctx);
  return reinterpret_cast<JitFunction>(block.code);
}

} // namespace prot::engine
"
      end
    end
  end
end
