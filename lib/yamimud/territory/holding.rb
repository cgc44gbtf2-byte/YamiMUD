# frozen_string_literal: true

module YamiMUD
  module Territory
    # One territory: its definition (a pack's or a builder's, or the one a
    # player founded, kept in its state) and its state, the document saved
    # as territory/state/<id>.json:
    #
    #   controller, state, since          who holds it, how, since when
    #   name                              a name its holder gave it
    #   def                               a founded territory's own definition (type, rooms, parent, seat)
    #   rooms_add, rooms_del              rooms added to and given up from its definition
    #   policies                          its holder's policies (over the definition's)
    #   stats                             its statistics (over the definition's)
    #   officers                          character ids who act for its controller here
    #   permits                           {character id => {topic or "all" => until}}
    #   pending                           a claim being established {by, as, until, method}
    #   offer                             a transfer offered {to, price, currency, by, until}
    #   upkeep                            {due, n, arrears, suspended}
    #   quota                             {character id => [window start, units]}
    #   seen                              when a member of its controller was last there
    #   history                           its changes of hands and state (capped)
    class Holding
      attr_reader :id, :defn, :type
      attr_accessor :st

      def initialize(id, defn, type, st)
        @id = id
        @defn = defn
        @type = type
        @st = st
      end

      # A field of the definition (founded: its own), then the type's.
      def [](key)
        k = key.to_s
        own = @defn ? @defn[k] : @st.dig("def", k)
        own.nil? ? @type&.[](k) : own
      end

      def founded? = @defn.nil?
      def name = @st["name"] || (@defn ? @defn.name : @st.dig("def", "name")) || @id
      def description = self["description"].to_s
      def level = @type ? @type["level"].to_i : 0
      def parent_id = self["parent"]&.to_s
      def controller = @st["controller"]
      def state = @st["state"] || "unclaimed"
      def held? = HELD.include?(state) && !controller.nil?
      def suspended? = @st.dig("upkeep", "suspended") == true
      def governing? = GOVERNED.include?(state) && !suspended?
      def protected? = self["protected"] == true || state == "protected"
      def treasury = (@defn && @defn["treasury"]) || "territory_#{@id}"
      def removed?(room_id) = (l = @st["rooms_del"]) ? l.include?(room_id) : false
      def own_rooms = (Array(@defn ? @defn["rooms"] : @st.dig("def", "rooms")) + Array(@st["rooms_add"])).uniq - Array(@st["rooms_del"])
      def areas = Array(@defn ? @defn["areas"] : nil)
      def zones = Array(@defn ? @defn["zones"] : nil)
      def seat = self["seat"] || own_rooms.first
      def stat(name) = stats[name.to_s].to_f

      def stats
        base = DEFAULT_STATS.merge(@type&.[]("stats") || {})
        base = base.merge(@defn["stats"] || {}) if @defn
        base.merge(@st["stats"] || {})
      end

      def to_s = name
      def inspect = "#<Territory #{@id} #{state} #{controller}>"
    end
  end
end
