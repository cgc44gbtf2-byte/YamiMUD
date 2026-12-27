# frozen_string_literal: true

module YamiMUD
  module Protocols
    # The GMCP packages this server supports (1.0.28): what the server's own
    # Core.Supports.Set lists (docs/PROTOCOLS.md#what-the-server-supports).
    # Filled by the engine, its systems and content packs; whether a package
    # is available is asked when a client negotiates, so a system switched
    # off or a pack unloaded is not listed.
    #
    # It is a statement about the server only. What a client declares is kept
    # by its Protocols::Client (gmcp_supports) and never mixed with this.
    class GmcpPackages
      # requires: configuration keys that must all be set (true, or any
      # value but false and empty); available: a block asked as well.
      Entry = Struct.new(:name, :version, :owner, :enabled, :requires, :available) do
        def label = "#{name} #{version}"
      end

      NAME = /\A[A-Za-z][A-Za-z0-9_-]*(?:\.[A-Za-z][A-Za-z0-9_-]*)*\z/

      # The name as it is sent, or nil when it is no package name.
      def self.valid_name?(name) = name.to_s.size <= 64 && name.to_s.match?(NAME)

      def self.check!(name, version)
        raise ContentError, "invalid GMCP package #{name.inspect}" unless valid_name?(name)
        raise ContentError, "GMCP package #{name}: the version must be a whole number from 1 to 999" unless version.is_a?(Integer) && version.between?(1, 999)
      end

      def initialize(config)
        @config = config
        @entries = {} # [name in lower case, owner] => Entry
      end

      # The same package may be registered by several owners (a pack that
      # sends its own Char.Vitals): it is listed once, with the highest
      # version available. Registering again replaces the owner's entry.
      def register(name, version: 1, owner: :core, enabled: true, requires: [], &available)
        self.class.check!(name, version)
        @entries[[name.to_s.downcase, owner]] =
          Entry.new(name.to_s, version, owner, enabled ? true : false, Array(requires).map(&:to_s).freeze, available)
      end

      def unregister_owner(owner) = @entries.delete_if { |(_, o), _| o == owner }

      # Switches a registered package on or off; false when there is none.
      def enable(name, on, owner: :core)
        e = @entries[[name.to_s.downcase, owner]] or return false
        e.enabled = on ? true : false
        true
      end

      def all = @entries.values.sort_by { |e| [e.name.downcase, e.owner.to_s] }

      # client: the Protocols::Client asking (some packages depend on the
      # transport), or nil for the server in general.
      def available?(entry, client = nil)
        return false unless entry.enabled && entry.requires.all? { |k| set?(@config[k]) }

        entry.available.nil? || (entry.available.call(client) ? true : false)
      rescue StandardError, ScriptError => e
        Log.exception(e, "GMCP package #{entry.name}")
        false
      end

      # ["Char.Login 1", "Room.Info 1", ...]
      def supported(client = nil)
        all.select { |e| available?(e, client) }.group_by { |e| e.name.downcase }.values.map { |l| l.max_by(&:version).label }
      end

      private

      def set?(value) = !(value.nil? || value == false || (value.respond_to?(:empty?) && value.empty?))
    end
  end
end
