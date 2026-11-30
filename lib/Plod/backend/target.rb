# frozen_string_literal: true

require 'yaml'
require_relative 'packet_policy'

module Plod
  module Backend
    class Target
      ATTRS = %i[name devices base ctor_base_args includes forward_decls port_body init_body env namespace params_type
                 inherited_fields declarations public_declarations register_backend preserve_zero_padding packet].freeze

      attr_reader(*ATTRS)

      def self.load(path, device: nil)
        targets = load_all(path)
        return targets.first if targets.one?

        raise Plod::Error, "target #{path}: select a device to use this bundle" unless device

        targets.find { |target| target.devices.include?(device.to_sym) } ||
          targets.find { |target| target.devices.empty? } ||
          raise(Plod::Error, "target #{path}: no target supports device '#{device}'")
      end

      def self.load_all(path)
        data = Plod.yaml_load_file(path)
        return [from_h(data, path)] unless data.is_a?(Hash) && data.key?('targets')

        entries = data.fetch('targets')
        unless entries.is_a?(Hash) && !entries.empty?
          raise Plod::Error, "target #{path}: 'targets' must be a nonempty mapping"
        end

        entries.map { |name, descriptor| from_h(descriptor, "#{path}:#{name}", name.to_s) }
      end

      def self.from_h(raw, path = nil, name = nil)
        raise Plod::Error, "target #{path}: descriptor must be a mapping" unless raw.is_a?(Hash)

        data = raw.transform_keys(&:to_sym)
        unknown = data.keys - ATTRS
        raise Plod::Error, "target #{path}: unknown keys #{unknown.join(', ')}" unless unknown.empty?

        target = new
        target.instance_variable_set(:@name, name || data[:name] || File.basename(path.to_s, '.yaml'))
        target.instance_variable_set(:@devices, (data[:devices] || []).map(&:to_sym))
        target.instance_variable_set(:@base, data[:base])
        target.instance_variable_set(:@ctor_base_args, data[:ctor_base_args] || 'params')
        target.instance_variable_set(:@includes, (data[:includes] || []).flatten(1))
        target.instance_variable_set(:@forward_decls, data[:forward_decls] || [])
        target.instance_variable_set(:@port_body, data[:port_body] || "return #{data[:base]}::getPort(if_name, idx);")
        target.instance_variable_set(:@init_body, data[:init_body] || "#{data[:base]}::init();")
        target.instance_variable_set(:@env, data[:env] || {})
        target.instance_variable_set(:@namespace, data[:namespace] || 'gem5')
        target.instance_variable_set(:@params_type, data[:params_type])
        target.instance_variable_set(:@inherited_fields, (data[:inherited_fields] || []).map(&:to_sym))
        target.instance_variable_set(:@declarations, data[:declarations] || '')
        target.instance_variable_set(:@public_declarations, data[:public_declarations] || '')
        target.instance_variable_set(:@register_backend, data[:register_backend] || 'legacy')
        target.instance_variable_set(:@preserve_zero_padding, data.fetch(:preserve_zero_padding, false))
        target.instance_variable_set(:@packet, data[:packet].nil? ? nil : PacketPolicy.new(data[:packet]))
        target.validate!(path)
        target
      end

      def validate!(path)
        where = "target #{path || name}"
        raise Plod::Error, "#{where}: 'base' is required" if @base.nil? || @base.empty?
        raise Plod::Error, "#{where}: 'base' must be a string" unless @base.is_a?(String)
        unless %w[legacy gem5_bank word custom].include?(@register_backend)
          raise Plod::Error, "#{where}: unknown register_backend '#{@register_backend}'"
        end
        return if @namespace.match?(/\A[A-Za-z_]\w*(?:::[A-Za-z_]\w*)*\z/)

        raise Plod::Error, "#{where}: invalid namespace '#{@namespace}'"
      end

      def supports_device?(device_name)
        @devices.empty? || @devices.include?(device_name.to_sym)
      end

      def env_rewrite(name)
        @env[name.to_s] || @env[name.to_sym]
      end

      class Registry
        def initialize(paths)
          @targets = {}
          paths.each do |dir|
            Dir[File.join(dir, '*.yaml')].each do |file|
              Target.load_all(file).each { |target| @targets[target.name.to_s] = target }
            end
          end
        end

        def [](name)
          @targets[name.to_s]
        end

        def all
          @targets.values
        end

        def for_device(device_name)
          all.find { |t| t.devices.include?(device_name.to_sym) }
        end
      end
    end
  end
end
