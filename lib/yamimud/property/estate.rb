# frozen_string_literal: true

module YamiMUD
  module Property
    # One property: its definition and its state, the document saved as
    # property/state/<id>.json:
    #
    #   owners {ref => share}, since        who owns it, in shares adding up to 100
    #   name, attrs                         its owners' name for it, attributes set on it
    #   rooms_add, ext {room => template}   rooms added by remodelling (extensions)
    #   tier, condition                     its advancement tier; its upkeep condition (0-100)
    #   listing, offer, auction             a public listing, a private offer, an auction
    #   lease, lease_offer                  a lease in force (and a sublease), one offered
    #   roles {character id => role}        managers and employees
    #   groups {name => {members, perms}}   custom permission groups
    #   perms {role => [permissions]}       its owners' permissions over the type's
    #   guests {character id => until}      temporary guest access
    #   code {salt, hash}, code_ok          an access code; who entered it, until when
    #   kv, keys                            the key version (changing the locks) and keys made
    #   furniture {item id => {cat, room}}  what is placed as furniture; flags_added {room => [flags]}
    #   jobs                                remodelling under way (worked out by the sweep)
    #   charges {name => {due, n, arrears}} taxes, maintenance and services
    #   statement, history                  its finances and its changes (capped)
    class Estate
      attr_reader :id, :defn, :type
      attr_accessor :st

      def initialize(id, defn, type, st)
        @id = id
        @defn = defn
        @type = type
        @st = st
      end

      def [](key)
        k = key.to_s
        own = @defn[k]
        own.nil? ? @type&.[](k) : own
      end

      def name = @st["name"] || @defn.name
      def description = self["description"].to_s
      def owners = @st["owners"] || {}
      def owned? = !owners.empty?
      def leased? = !@st["lease"].nil?
      def listed? = !@st["listing"].nil?
      def area_key = (self["area"] || Array(@defn["rooms"]).first.to_s.split(":").first)
      def rooms = (Array(@defn["rooms"]) + Array(@st["rooms_add"])).uniq
      def tier_id = @st["tier"] || @defn["tier"]
      def account_name = "property_#{@id}"
      def condition = (@st["condition"] || 100.0).to_f

      def state
        return "leased" if leased?
        return "owned" if owned?

        listed? || self["price"] ? "available" : "vacant"
      end

      def to_s = name
      def inspect = "#<Property #{@id} #{state} #{owners.keys.join(',')}>"
    end
  end
end
