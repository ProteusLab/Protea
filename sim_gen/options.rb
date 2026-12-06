# frozen_string_literal: true

require 'optparse'

module SimGen
  module Options
    module_function

    def parse!(argv, jit_names:)
      selected_jits = []
      parser = OptionParser.new do |opts|
        opts.banner = 'Usage: sim_gen.rb [--jit NAME]... IR.yaml'
        opts.on('--jit NAME', "Generate a JIT backend (#{jit_names.join(', ')})") do |name|
          unless jit_names.include?(name)
            raise OptionParser::InvalidArgument, "unknown JIT backend #{name.inspect}"
          end

          selected_jits << name
        end
      end

      parser.permute!(argv)
      abort parser.to_s unless argv.size == 1

      [argv.first, selected_jits]
    rescue OptionParser::ParseError => error
      abort "#{error.message}\n#{parser}"
    end
  end
end
