# frozen_string_literal: true

module YamiMUD
  module AI
    # What an activity sees while scoring or performing: the NPC, its mind
    # and helpers over the world. Built once per decision; lookups are
    # memoised for that decision only.
    class Context
      attr_reader :brain, :npc, :mind, :now

      def initialize(brain, npc, mind, now)
        @brain = brain
        @npc = npc
        @mind = mind
        @now = now
        @memo = {}
      end

      def engine = @brain.engine
      def world = @brain.world
      def api = engine.api
      def spec = @mind.spec
      def room = @npc.room
      def room_id = @npc.room&.id
      def need(name) = @mind.need(name)
      def satisfy(name, amount) = @mind.satisfy!(name, amount)
      def trait(name) = @mind.trait(name)
      def currency = engine.gameplay&.default_currency || "coins"
      def clock = @memo[:clock] ||= engine.environment.clock_for(room)
      def phase = clock.phase
      def hour = clock.hour
      def known_room(key) = @mind.know(key.to_s)&.dig("r")

      def scheduled?(activity_id)
        Array(spec["schedule"]).any? { |e| e["activity"] == activity_id && in_hours?(e["at"]) }
      end

      def in_hours?(range)
        from, to = range.split("-").map(&:to_i)
        from <= to ? hour.between?(from, to - 1) : (hour >= from || hour < to)
      end

      def work_hours? = in_hours?(spec["work_hours"] || occupation&.[](:hours)&.to_s || "8-17")

      def occupation
        return @memo[:occ] if @memo.key?(:occ)

        @memo[:occ] = spec["occupation"] && engine.content.get(:occupation, spec["occupation"])
      end

      def occupation_hook(name)
        defn = occupation or return
        return unless defn.hook?(name)

        Security::Guard.section("occupation #{defn.id}") { defn.call(name, self) }
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.warn("occupation #{defn&.id} #{name} for #{@npc.id}: #{e.class}: #{e.message}")
      end

      # -- speech -------------------------------------------------------------------

      def emote(text)
        r = room or return
        r.broadcast("#{@npc.name.sub(/\A./, &:upcase)} #{text}") if @brain.watched?(r)
      end

      def say(text) = emote("says, '#{text}'")

      # -- food and trading --------------------------------------------------------------

      def food_protos = Array(spec["food"])

      def food_in_hand
        @npc.items.find { |i| food_protos.include?(i.proto_id) || i.flag?("food") }
      end

      # [shop entry, room id] of a known shop selling food the NPC can afford.
      def food_shop
        return @memo[:food_shop] if @memo.key?(:food_shop)

        @memo[:food_shop] = known_shops.find do |shop, _room|
          (Array(shop["sells"]) & food_protos).any? { |p| affordable?(shop, p) }
        end
      end

      def buy_food
        found = engine.gameplay&.commerce&.shop_in(room) or return nil
        shop, keeper = found
        c = engine.gameplay.commerce
        offer = c.offers(shop, @npc).find { |o| food_protos.include?(o.proto.id) && @npc.balance(c.currency(shop)) >= o.price }
        return nil unless offer

        items, = c.buy(@npc, shop, offer, 1, keeper: keeper)
        @mind.relate!("n:#{keeper.id}", affinity: 1, familiarity: 2, now: now) if keeper
        items.first
      rescue ValidationError
        nil
      end

      def affordable?(shop, proto_id)
        c = engine.gameplay&.commerce or return false
        proto = world.prototype(proto_id) or return false
        @npc.balance(c.currency(shop)) >= c.buy_price(shop, proto, @npc)
      end

      def known_shops
        gp = engine.gameplay or return []
        @mind.known("shop:").filter_map do |key, e|
          shop = gp.index.get("shop", key.delete_prefix("shop:"))
          shop ? [shop, e["r"]] : nil
        end
      end

      def sellables
        @memo[:sellables] ||= @npc.items.select { |i| Array(spec["sells"]).include?(i.proto_id) }
      end

      # [shop entry, room id] of a known shop that buys what the NPC sells.
      def selling_shop
        return @memo[:sell_shop] if @memo.key?(:sell_shop)

        c = engine.gameplay&.commerce
        @memo[:sell_shop] = c && known_shops.find { |shop, _| sellables.any? { |i| c.sell_price(shop, i, @npc) } }
      end

      def sell_all
        found = engine.gameplay&.commerce&.shop_in(room) or return 0
        shop, keeper = found
        sellables.dup.count do |item|
          engine.gameplay.commerce.sell(@npc, shop, item, keeper: keeper)
          true
        rescue ValidationError
          false
        end
      end

      # -- people -------------------------------------------------------------------------

      def company
        @memo[:company] ||= (room&.actors || []).reject do |a|
          a.equal?(@npc) || a.flag?("sleeping") || (a.is_a?(Mobile) && !@brain.mind?(a))
        end
      end

      def friend_room
        @mind.friends.each do |id|
          next unless id.start_with?("n:")

          other = world.find(id.delete_prefix("n:"))
          r = other&.room
          return r.id if r && r.area.equal?(room&.area) && !r.equal?(room)
        end
        nil
      end

      def relation_id(actor) = actor.is_a?(Character) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"

      def chat_with(other)
        warmth = ((trait(:sociability) - 0.4) * 4).round + rand(-1..2)
        @mind.relate!(relation_id(other), affinity: warmth, familiarity: 3, now: now)
        @mind.remember("met", relation_id(other), now: now, room: room_id, salience: 2)
        if (other_mind = @brain.mind(other))
          other_mind.relate!(relation_id(@npc), affinity: warmth, familiarity: 3, now: now)
          other_mind.satisfy!(:social, 15)
        end
        emote("chats with #{other.name}.")
      end

      # -- curiosity and perception ---------------------------------------------------------

      def curious_about
        return @memo[:curious] if @memo.key?(:curious)

        @memo[:curious] = @mind.recall("noticed").select { |m| m["r"] && m["r"] != room_id && (now - m["t"].to_f) < 3600 }
                               .max_by { |m| m["v"].to_i }
      end

      # Learns what is useful in the current room: shops, resource nodes.
      def perceive_room
        r = room or return
        if (found = engine.gameplay&.commerce&.shop_in(r))
          @mind.learn!("shop:#{found[0].key}", room: r.id, now: now)
        end
        engine.interactions&.resources&.nodes_in(r)&.each do |node|
          @mind.learn!("resource:#{node.proto_id}", room: r.id, now: now)
        end
      end

      # -- gathering ---------------------------------------------------------------------------

      # [proto, room id] of a resource the NPC gathers and knows (or can find nearby).
      def gather_node
        return @memo[:gather] if @memo.key?(:gather)

        @memo[:gather] = find_gather_node
      end

      def find_gather_node
        res = engine.interactions&.resources or return nil
        Array(spec["gather"]).each do |proto|
          k = @mind.know("resource:#{proto}")
          return [proto, k["r"]] if k && res.available_in?(world.room(k["r"]), proto)

          node = res.find_available(proto, near: room)
          next unless node

          @mind.learn!("resource:#{proto}", room: node.room.id, now: now)
          return [proto, node.room.id]
        end
        nil
      end

      def harvest_here
        res = engine.interactions&.resources or return false
        Array(spec["gather"]).each do |proto|
          node = res.nodes_in(room).find { |n| res.res_spec(n)["yields"] == proto && res.quantity(n).positive? } or next
          got = res.harvest(@npc, node)
          return true if got
        rescue ValidationError
          @mind.forget_fact!("resource:#{proto}")
          next
        end
        false
      end

      # -- danger ----------------------------------------------------------------------------

      def danger_at(room_id)
        return 0.0 unless room_id

        @brain.danger_level(world.room(room_id))
      end

      def fled_from = @mind.state["fled"]

      # Home if safe, else the nearest room (within 4 exits) with no danger.
      def safe_room
        @mind.state["fled"] = room_id if danger_at(room_id).positive?
        home = @mind.home
        return home if home && home != room_id && danger_at(home).zero?

        seen = { room_id => true }
        frontier = [room]
        4.times do
          nxt = []
          frontier.each do |r|
            r.exits.each_value do |ex|
              next if seen[ex.to] || ex.secret?

              seen[ex.to] = true
              t = world.room(ex.to) or next
              return t.id if danger_at(t.id).zero?

              nxt << t
            end
          end
          frontier = nxt
        end
        nil
      end

      def random_neighbour
        exits = room&.exits&.values&.reject { |ex| ex.secret? || ex.closed? } || []
        exits.sample&.to
      end
    end
  end
end
