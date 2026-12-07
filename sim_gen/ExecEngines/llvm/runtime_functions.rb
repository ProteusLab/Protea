# frozen_string_literal: true

require 'Utility/gen_emitter'

module SimGen
  module LLVMJIT
    module RuntimeFunctionsHeader
      module_function

      def generate_memory_initializers(emitter, access)
        name = access.fetch(:name)
        emitter.emit_line("read#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kRead#{name}Symbol, builder.getInt64Ty(), cpuPtrType, addressType);")
        emitter.emit_line("write#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kWrite#{name}Symbol, builder.getVoidTy(), cpuPtrType, addressType, builder.getInt64Ty());")
      end

      def generate_memory_accessors(emitter, access)
        name = access.fetch(:name)
        emitter.emit_line("[[nodiscard]] llvm::Value *#{access.fetch(:load)}(llvm::Value *address) const {")
        emitter.increase_indent
        emitter.emit_line("auto *value = builder_.CreateCall(read#{name}_, {cpu_, memoryAddress(address)});")
        emitter.emit_line("return builder_.CreateZExtOrTrunc(value, builder_.getIntNTy(#{access.fetch(:bits)}));")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void #{access.fetch(:store)}(llvm::Value *address, llvm::Value *value) const {")
        emitter.increase_indent
        emitter.emit_line('auto *stored = builder_.CreateZExtOrTrunc(value, builder_.getInt64Ty());')
        emitter.emit_line("builder_.CreateCall(write#{name}_, {cpu_, memoryAddress(address), stored});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate_register_accessors(emitter, register)
        name = register.fetch(:name)
        type = "builder_.getIntNTy(#{register.fetch(:bits)})"
        indexed = register[:index_bits]
        index_param = indexed ? 'llvm::ConstantInt *index' : ''
        address = indexed ? "builder_.CreateGEP(#{type}, data#{name}_, index)" : 'pcAddress_'
        store_params = indexed ? "#{index_param}, llvm::Value *value" : 'llvm::Value *value'

        emitter.emit_line("[[nodiscard]] llvm::Value *#{register.fetch(:load)}(#{index_param}) const {")
        emitter.increase_indent
        emitter.emit_line("return builder_.CreateLoad(#{type}, #{address});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void #{register.fetch(:store)}(#{store_params}) const {")
        emitter.increase_indent
        if indexed
          register.fetch(:zero_indices).each do |index|
            emitter.emit_line("if (index->equalsInt(#{index})) {")
            emitter.emit_line('  return;')
            emitter.emit_line('}')
          end
        end
        emitter.emit_line("builder_.CreateStore(value, #{address});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate(registers, memory, callbacks)
        initializers = Utility::GenEmitter.new(4)
        initializers.increase_indent
        accessors = Utility::GenEmitter.new
        accessors.increase_indent
        members = Utility::GenEmitter.new
        members.increase_indent

        registers.each { |register| generate_register_accessors(accessors, register) }
        Helper.indexed_registers(registers).each do |register|
          name = register.fetch(:name)
          initializers.emit_line("data#{name}_ = cpuFieldAddress(registerFileOffset<&state::CPU::m_#{name}>());")
          members.emit_line("llvm::Value *data#{name}_;")
        end

        initializers.emit_line('auto *addressType = builder.getIntNTy(std::numeric_limits<isa::Addr>::digits);') unless memory.empty?
        memory.each do |access|
          name = access.fetch(:name)
          generate_memory_initializers(initializers, access)
          generate_memory_accessors(accessors, access)
          members.emit_line("llvm::FunctionCallee read#{name}_;")
          members.emit_line("llvm::FunctionCallee write#{name}_;")
        end

        callbacks.each do |callback|
          name = callback.fetch(:name)
          initializers.emit_line("#{name}_ = module.getOrInsertFunction(")
          initializers.emit_line("    #{callback.fetch(:constant)}, builder.getVoidTy(), cpuPtrType);")
          accessors.emit_line("void #{name}() const {")
          accessors.increase_indent
          accessors.emit_line("builder_.CreateCall(#{name}_, {cpu_});")
          accessors.decrease_indent
          accessors.emit_line('}')
          accessors.emit_blank_line
          members.emit_line("llvm::FunctionCallee #{name}_;")
        end

        <<~CPP
          #pragma once

          #include "llvm_runtime_symbols.hh"
          #include "cpu_state.hh"

          #include <llvm/IR/IRBuilder.h>
          #include <llvm/IR/Module.h>

          #include <cstddef>
          #include <cstdint>
          #include <limits>
          #include <type_traits>

          namespace prot::engine {

          class RuntimeFunctions {
            static_assert(std::is_standard_layout_v<state::CPU>);

          public:
            RuntimeFunctions(llvm::Module &module, llvm::IRBuilder<> &builder, llvm::Value *cpu)
                : builder_(builder), cpu_(cpu),
                  pcAddress_(cpuFieldAddress(offsetof(state::CPU, m_pc))),
                  icountAddress_(cpuFieldAddress(offsetof(state::CPU, m_icount))) {
              auto *cpuPtrType = builder.getPtrTy();
          #{initializers}
            }

          #{accessors}
            void increaseICount(std::size_t amount) const {
              auto *type = builder_.getIntNTy(std::numeric_limits<std::size_t>::digits);
              auto *count = builder_.CreateLoad(type, icountAddress_);
              builder_.CreateStore(builder_.CreateAdd(count, llvm::ConstantInt::get(type, amount)),
                                   icountAddress_);
            }

          private:
            template <auto RegisterFile> static std::size_t registerFileOffset() {
              // Compute the native offset once, including the register array's layout.
              static const auto offset = [] {
                state::CPU layout{nullptr};
                const auto *data = (layout.*RegisterFile).data();
                return reinterpret_cast<std::uintptr_t>(data) -
                       reinterpret_cast<std::uintptr_t>(&layout);
              }();
              return offset;
            }

            llvm::Value *cpuFieldAddress(std::size_t offset) const {
              return builder_.CreateConstGEP1_64(builder_.getInt8Ty(), cpu_, offset);
            }

            llvm::Value *memoryAddress(llvm::Value *address) const {
              auto *type = builder_.getIntNTy(std::numeric_limits<isa::Addr>::digits);
              return builder_.CreateZExtOrTrunc(address, type);
            }

            llvm::IRBuilder<> &builder_;
            llvm::Value *cpu_;
            llvm::Value *pcAddress_;
            llvm::Value *icountAddress_;
          #{members}
          };

          } // namespace prot::engine
        CPP
      end
    end
  end
end
