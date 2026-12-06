# frozen_string_literal: true

require 'Utility/gen_emitter'

module SimGen
  module LLVMJIT
    module RuntimeCallsHeader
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
        emitter.emit_line("return context_.builder.CreateCall(read#{name}_, {context_.cpu#{index_arg}});")
        emitter.decrease_indent
        emitter.emit_line('}')
        emitter.emit_blank_line
        emitter.emit_line("void store#{name}(#{store_params}) const {")
        emitter.increase_indent
        emitter.emit_line("context_.builder.CreateCall(write#{name}_, {context_.cpu#{index_arg}, value});")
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

          #include "emitContext.hh"
          #include "llvm_runtime_symbols.hh"

          #include <llvm/IR/Module.h>

          #include <cstdint>
          #include <limits>

          namespace prot::engine {

          class RuntimeCalls {
          public:
            RuntimeCalls(llvm::Module &module, EmitContext &context) : context_(context) {
              auto &builder = context_.builder;
              auto *cpuPtrType = builder.getPtrTy();
          #{initializers}
              increaseICount_ = module.getOrInsertFunction(
                  kIncreaseICountSymbol, builder.getVoidTy(), cpuPtrType);
            }

          #{accessors}
            void increaseICount() const {
              context_.builder.CreateCall(increaseICount_, {context_.cpu});
            }

          private:
            EmitContext &context_;
          #{members}
            llvm::FunctionCallee increaseICount_;
          };

          } // namespace prot::engine
        CPP
      end
    end
  end
end
