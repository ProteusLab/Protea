# frozen_string_literal: true

require 'Utility/gen_emitter'

module SimGen
  module LLVMJIT
    module RuntimeFunctionsHeader
      module_function

      def generate_initializers(emitter, name, type, indexed)
        index_type = indexed ? ', builder.getInt32Ty()' : ''
        emitter.emit_line("auto *type#{name} = builder.getIntNTy(std::numeric_limits<#{type}>::digits);")
        emitter.emit_line("read#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kRead#{name}Symbol, type#{name}, cpuPtrType#{index_type});")
        emitter.emit_line("write#{name}_ = module.getOrInsertFunction(")
        emitter.emit_line("    kWrite#{name}Symbol, builder.getVoidTy(), cpuPtrType#{index_type}, type#{name});")
      end

      def generate_accessors(emitter, name, indexed)
        index_param = indexed ? 'llvm::Value *index' : ''
        index_arg = indexed ? ', index' : ''
        store_params = indexed ? "#{index_param}, llvm::Value *value" : 'llvm::Value *value'

        emitter.emit_line("[[nodiscard]] llvm::Value *load#{name}(#{index_param}) const {")
        emitter.increase_indent
        emitter.emit_line("return builder_.CreateCall(read#{name}_, {cpu_#{index_arg}});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void store#{name}(#{store_params}) const {")
        emitter.increase_indent
        emitter.emit_line("builder_.CreateCall(write#{name}_, {cpu_#{index_arg}, value});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
      end

      def generate(registers)
        initializers = Utility::GenEmitter.new(4)
        initializers.increase_indent
        accessors = Utility::GenEmitter.new
        accessors.increase_indent
        members = Utility::GenEmitter.new
        members.increase_indent

        registers.each do |register|
          name = register.fetch(:name)
          indexed = register.fetch(:indexed)
          generate_initializers(initializers, name, register.fetch(:type), indexed)
          generate_accessors(accessors, name, indexed)
          members.emit_line("llvm::FunctionCallee read#{name}_;")
          members.emit_line("llvm::FunctionCallee write#{name}_;")
        end

        <<~CPP
          #pragma once

          #include "llvm_runtime_symbols.hh"

          #include <llvm/IR/IRBuilder.h>
          #include <llvm/IR/Module.h>

          #include <cstdint>
          #include <limits>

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
