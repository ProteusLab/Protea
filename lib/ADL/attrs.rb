module SimInfra
    module InterfaceAttrs
        ATTRS = %i[is_trap is_sys is_mem_read is_mem_write is_barrier].freeze

        def self.each(&block)
            ATTRS.each(&block)
        end

        def self.to_a
            ATTRS
        end

        def self.names
            ATTRS
        end

        def self.valid?(attr)
            ATTRS.include?(attr)
        end

        ATTRS.each { |a| define_method(a) { a } }
    end
end
