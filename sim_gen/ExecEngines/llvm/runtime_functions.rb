# frozen_string_literal: true

require 'Utility/gen_emitter'

module SimGen
  module LLVMJIT
    module RuntimeFunctionsHeader
      module_function

      def generate_initializers(emitter, access)
        name = access.fetch(:name)
        abi_type = access.fetch(:abi_type)
        index_type = access.fetch(:index_type)
        index_arg = index_type ? ", builder.getIntNTy(std::numeric_limits<#{index_type}>::digits)" : ''
        emitter.emit_line("auto *type#{name} = builder.getIntNTy(std::numeric_limits<#{abi_type}>::digits);")
        emitter.emit_line("read#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kRead#{name}Symbol, type#{name}, cpuPtrType#{index_arg});")
        emitter.emit_line("write#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kWrite#{name}Symbol, builder.getVoidTy(), cpuPtrType#{index_arg}, type#{name});")
      end

      def generate_accessors(emitter, access)
        name = access.fetch(:name)
        indexed = access.fetch(:index_type)
        index_param = indexed ? 'llvm::Value *index' : ''
        index_arg = indexed ? ', index' : ''
        store_params = indexed ? "#{index_param}, llvm::Value *value" : 'llvm::Value *value'
        if access[:memory]
          index_arg = ', memoryAddress(index)'
          stored_value = 'builder_.CreateZExtOrTrunc(value, builder_.getInt64Ty())'
        else
          stored_value = 'value'
        end

        emitter.emit_line("[[nodiscard]] llvm::Value *load#{name}(#{index_param}) const {")
        emitter.increase_indent
        if access[:memory]
          emitter.emit_line("auto *value = builder_.CreateCall(read#{name}_, {cpu_#{index_arg}});")
          emitter.emit_line("return builder_.CreateZExtOrTrunc(value, builder_.getIntNTy(#{access.fetch(:bits)}));")
        else
          emitter.emit_line("return builder_.CreateCall(read#{name}_, {cpu_#{index_arg}});")
        end
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void store#{name}(#{store_params}) const {")
        emitter.increase_indent
        emitter.emit_line("builder_.CreateCall(write#{name}_, {cpu_#{index_arg}, #{stored_value}});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate(entries)
        initializers = Utility::GenEmitter.new(4)
        initializers.increase_indent
        accessors = Utility::GenEmitter.new
        accessors.increase_indent
        members = Utility::GenEmitter.new
        members.increase_indent

        entries.each do |access|
          name = access.fetch(:name)
          generate_initializers(initializers, access)
          generate_accessors(accessors, access)
          members.emit_line("llvm::FunctionCallee read#{name}_;")
          members.emit_line("llvm::FunctionCallee write#{name}_;")
        end

        <<~CPP
          #pragma once

          #include "llvm_runtime_symbols.hh"

          #include <llvm/IR/IRBuilder.h>
          #include <llvm/IR/Module.h>

          #include <cstddef>
          #include <cstdint>
          #include <limits>

          #include "isa.hh"

          namespace prot::engine {

          class RuntimeFunctions {
          public:
            RuntimeFunctions(llvm::Module &module, llvm::IRBuilder<> &builder, llvm::Value *cpu)
                : builder_(builder), cpu_(cpu) {
              auto *cpuPtrType = builder.getPtrTy();
          #{initializers}
              increaseICount_ = module.getOrInsertFunction(
                  kIncreaseICountSymbol, builder.getVoidTy(), cpuPtrType);
            }

          #{accessors}
            void increaseICount() const {
              builder_.CreateCall(increaseICount_, {cpu_});
            }

          private:
            llvm::Value *memoryAddress(llvm::Value *address) const {
              auto *type = builder_.getIntNTy(std::numeric_limits<isa::Addr>::digits);
              return builder_.CreateZExtOrTrunc(address, type);
            }

            llvm::IRBuilder<> &builder_;
            llvm::Value *cpu_;
          #{members}
            llvm::FunctionCallee increaseICount_;
          };

          } // namespace prot::engine
        CPP
      end
    end
  end
end
