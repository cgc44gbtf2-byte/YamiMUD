# frozen_string_literal: true

module YamiMUD
  module Economy
    # Tolls (engine.economy.tolls): fixed charges for entering rooms or
    # passing exits, defined in packs or the Studio:
    #
    #   toll :old_bridge, name: "The old bridge", exits: %w[market:square:south], amount: 2, currency: :crowns,
    #                     per: :both, treasury: "crown", exempt: %w[flag:courier]
    #   toll :city_gate, rooms: %w[city:gate], amount: 5          # entering the room from outside it
    #
    # per: person (walking), vehicle (driving through: the driver pays,
    # once for the vehicle), both. Characters pay; NPCs only with npcs: true.
    # exempt: classless requirements ("flag:courier", "role:builder", a
    # pack's economy_requirement kinds); whoever meets them all passes free.
    #
    # The toll is paid at the gate, as the move starts: a mover who can't
    # pay is turned back ("The old bridge charges 2 copper bits."). Paid
    # into the treasury, or out of the economy when there is none. A trade
    # route lists the tolls on its way (tolls:), which each caravan pays
    # from the destination's till; what that adds is part of the goods'
    # landed cost (Logistics).
    #
    # Policy: economy_policy logistics: { tolls: false } turns them off.
    class Tolls
      def initialize(system)
        @s = system
        @index_for = nil
      end

      def settings = @s.policy("logistics") || DEFAULT_POLICY["logistics"]
      def on? = settings["tolls"] != false

      def start
        ev = @s.engine.events
        ev.unsubscribe_owner(:economy_tolls)
        # Last of the vetoes: only a move everything else allows is charged.
        ev.subscribe(:before_move, owner: :economy_tolls, priority: -100) { |e| YamiMUD.best_effort("tolls: walk") { on_foot(e) } }
        ev.subscribe(:vehicle_departing, owner: :economy_tolls, priority: -100) { |e| YamiMUD.best_effort("tolls: drive") { by_vehicle(e) } }
        # Moves through an exit that don't ask first (fleeing, pursuing a
        # fight): charged on arrival; whoever can't pay slips through unpaid,
        # and the game hears of it (economy_toll_evaded: guards, a fine...).
        ev.subscribe(:actor_entered, owner: :economy_tolls, priority: -100) { |e| YamiMUD.best_effort("tolls: arrival") { arrived(e) } }
        ev.subscribe(:character_logout, owner: :economy_tolls) { |e| paid_moves.delete(e[:character]) }
        ev.subscribe(:entity_destroyed, owner: :economy_tolls) { |e| paid_moves.delete(e[:entity]) }
      end

      # The move a walker has paid for at the gate (so arriving isn't charged again).
      def paid_moves = (@paid_moves ||= {}.compare_by_identity)

      def arrived(e)
        actor = e[:actor]
        paid = paid_moves.delete(actor)
        from = e[:from]
        dir = e[:direction] or return # (teleports, transfers, boarding: no exit taken)
        return if paid && paid == [from, e[:room]]

        list = due(from, dir, e[:room], "person", actor: actor)
        return if list.empty?

        charge!(actor, list, from)
      rescue ValidationError
        list.select { |t| payer?(actor, t) && !exempt?(actor, t) }.each do |t|
          @s.tell_char(actor, "You slip past #{t.name} without paying.") if actor.respond_to?(:send_text)
          @s.events.publish(:economy_toll_evaded, toll: t.id, actor: actor, amount: t["amount"].to_i, currency: currency_of(t, from))
        end
      end

      # [exit index, room index] for the definitions in force.
      def index
        defs = @s.defs
        return @index if @index_for.equal?(defs)

        exits = {}
        rooms = {}
        defs.all(:toll).each_value do |t|
          next if t["enabled"] == false

          Array(t["exits"]).each { |e| (exits[e.to_s] ||= []) << t }
          Array(t["rooms"]).each { |r| (rooms[r.to_s] ||= []) << t }
        end
        @index_for = defs
        @index = [exits, rooms]
      end

      # Other systems' tolls (a territory's entry fee):
      #   register_toll_source(:territory) { |actor, from, to, how| [toll, ...] }
      # A toll answers id, name and [] ("amount", "currency", "treasury",
      # "per", "npcs"); whom it spares is the source's to decide.
      SourceToll = Struct.new(:id, :name, :data) do
        def [](key) = data[key.to_s]
      end

      def register_toll_source(name, &blk)
        raise ArgumentError, "register_toll_source needs a block" unless blk

        toll_sources[name.to_s] = blk
      end

      def unregister_toll_source(name) = toll_sources.delete(name.to_s)
      def toll_sources = (@toll_sources ||= {})

      # The tolls due for going from `from` through `dir` into `to`, by `how` ("person" or "vehicle").
      def due(from, dir, to, how, actor: nil)
        return [] unless on? && from && to

        exits, rooms = index
        list = []
        list.concat(exits["#{from.id}:#{dir}"] || []) unless exits.empty?
        rooms[to.id]&.each { |t| list << t unless Array(t["rooms"]).include?(from.id) } # (entering, not moving about inside)
        if actor && !toll_sources.empty?
          toll_sources.each do |name, blk|
            more = YamiMUD.best_effort("toll source #{name}") { blk.call(actor, from, to, how) }
            next if more.nil? || more.empty?

            Array(more).each { |t| list << t if t.respond_to?(:id) && t.respond_to?(:[]) }
          end
        end
        return list if list.empty?

        list.uniq.select { |t| [how, "both"].include?(t["per"] || "person") }
      end

      def exempt?(actor, toll)
        list = Array(toll["exempt"])
        !list.empty? && @s.unmet_requirement(actor, list).nil?
      end

      def payer?(actor, toll) = actor.is_a?(Character) || (toll["npcs"] == true && actor.is_a?(Actor))

      def currency_of(toll, room) = (toll["currency"] || @s.default_currency(room)).to_s

      # Charges `actor` the tolls in `list`; all or none. Returns what was
      # paid, or raises with why not.
      def charge!(actor, list, room)
        list = list.select { |t| payer?(actor, t) && !exempt?(actor, t) }
        return [] if list.empty?

        need = Hash.new(0)
        list.each { |t| need[currency_of(t, room)] += t["amount"].to_i }
        need.each do |cur, n|
          next if @s.carried(actor, cur) >= n

          names = list.select { |t| currency_of(t, room) == cur }.map(&:name).join(" and ")
          raise ValidationError, "#{names} #{list.size > 1 ? 'charge' : 'charges'} #{@s.fmt(cur, n)}; you have #{@s.fmt(cur, @s.carried(actor, cur))}."
        end
        @s.atomic do
          list.each do |t|
            cur = currency_of(t, room)
            to = t["treasury"] && @s.treasury!(@s.treasury_id(t["treasury"]))
            @s.charge(actor, cur, t["amount"].to_i, to: to, sink: "toll", meta: { "toll" => t.id })
          end
        end
        list.each do |t|
          @s.tell_char(actor, "You pay #{@s.fmt(currency_of(t, room), t['amount'].to_i)} at #{t.name}.") if actor.respond_to?(:send_text)
          @s.events.publish(:economy_toll_paid, toll: t.id, actor: actor, amount: t["amount"].to_i, currency: currency_of(t, room))
        end
        list
      end

      def on_foot(e)
        return if e.cancelled?

        actor = e[:actor]
        ex = e[:exit]
        list = due(e[:from], ex&.direction, e[:to], "person", actor: actor)
        return if list.empty?

        charge!(actor, list, e[:from])
        paid_moves[actor] = [e[:from], e[:to]]
      rescue ValidationError => err
        e.cancel!(err.message)
      end

      def by_vehicle(e)
        return if e.cancelled?

        v = e[:vehicle]
        plan = e[:plan]
        # (whoever steers, or sent it with "travel" and allowed what it costs)
        driver = [e[:by], e[:ordered_by]].find { |x| x.is_a?(Actor) }
        # (autopilot, remote control: the owner pays, if in the game)
        driver ||= @s.engine.vehicles.owners(v).find { |o| o.start_with?("c:") }&.then { |o| @s.world.character(o.delete_prefix("c:")) }
        list = due(plan.from, plan.exit&.direction, plan.to, "vehicle", actor: driver)
        return if list.empty?

        unless driver
          e.cancel!("#{list.map(&:name).join(' and ')}: nobody aboard can pay the toll.")
          return
        end
        charge!(driver, list, plan.from)
      rescue ValidationError => err
        e.cancel!(err.message)
      end

      # What a trade route's tolls come to, per currency.
      def route_tolls(route)
        Array(route["tolls"]).filter_map { |id| @s.defs.toll(id) }.reject { |t| t["enabled"] == false }
      end
    end
  end
end
