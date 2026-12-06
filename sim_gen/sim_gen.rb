#!/usr/bin/ruby
# frozen_string_literal: true

require 'sim_gen/CPUState/cpu_state'
require 'sim_gen/Decoders/decoder'
require 'sim_gen/ISA/isa'
require 'sim_gen/ExecEngines/naive_interpreter'
require 'sim_gen/ExecEngines/base_exec_engine'
require 'sim_gen/Hart/hart'

require_relative 'options'
require 'fileutils'
require 'yaml'

jit_generators = {
  'llvm-jit' => lambda do |input_ir|
    require 'sim_gen/ExecEngines/llvm/llvm_jit'
    SimGen::LLVMJIT.generate_files(input_ir)
  end
}

ir_path, selected_jits = SimGen::Options.parse!(ARGV, jit_names: jit_generators.keys)
yaml_data = YAML.load_file(ir_path)
yaml_data[:isa_name] = "RISCV"

File.write('cpu_state.hh', SimGen::CPUState::Header.generate_cpu_state(yaml_data))
File.write('base_exec_engine.hh', SimGen::BaseExecEngine::Header.generate_base_exec_engine(yaml_data))
File.write('base_exec_engine.cc', SimGen::BaseExecEngine::TranslationUnit.generate_base_exec_engine(yaml_data))
File.write('naive_interpreter.hh', SimGen::NaiveInterpreter::Header.generate_naive_interpreter(yaml_data))
File.write('naive_interpreter.cc', SimGen::NaiveInterpreter::TranslationUnit.generate_naive_interpreter(yaml_data))
File.write('decoder.hh', SimGen::Decoder::Header.generate_decoder(yaml_data))
File.write('decoder.cc', SimGen::Decoder::TranslationUnit.generate_decoder(yaml_data))
File.write('isa.hh', SimGen::ISA::Header.generate_isa_header(yaml_data))
File.write('hart.hh', SimGen::Hart::Header.generate_hart(yaml_data))
File.write('hart.cc', SimGen::Hart::TranslationUnit.generate_hart(yaml_data))

selected_jits.uniq.each do |name|
  jit_generators.fetch(name).call(yaml_data).each do |filename, content|
    FileUtils.mkdir_p(File.dirname(filename))
    File.write(filename, content)
  end
end
