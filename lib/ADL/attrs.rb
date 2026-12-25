module SimInfra
    module Attrs
        def self.extended(mod)
            mod::ATTRS.each { |a| mod.define_method(a) { a } }
        end

        def names = self::ATTRS

        def valid?(attr) = names.include?(attr)

        def check!(attrs, owner)
            attrs = (attrs || []).uniq
            unknown = attrs - names
            unless unknown.empty?
                raise "#{owner}: unknown #{name.split('::').last} #{unknown}; valid: #{names.join(', ')}"
            end

            attrs
        end
    end

    module RegisterAttrs
        ATTRS = %i[zero pc link].freeze
        extend Attrs
    end

    module InstructionAttrs
        ATTRS = %i[is_call is_return].freeze
        extend Attrs
    end

    module InterfaceAttrs
        ATTRS = %i[is_trap is_sys is_mem_read is_mem_write is_barrier].freeze
        extend Attrs
    end
end
