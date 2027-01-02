# frozen_string_literal: true

module YamiMUD
  module Interact
    # Mechanisms, furniture and resource nodes (engine.interactions).
    #
    # State lives on the item: props "mech" ({"state", "hp", "broken"}) and
    # "res" ({"q" quantity, "t" time of the last regeneration}). Changes are
    # hard changes, so a player's "The lever clicks." is only shown once it
    # is on disk. Linked mechanisms find each other through a channel index
    # kept as items are registered; resource regeneration is one scheduler
    # task per depleted node, cancelled once it is full. Nothing scans the
    # world.
    #
    # Events: mechanism_changed (item, from, to, actor), mechanism_broken,
    # mechanism_repaired, harvested (actor, node, items), resource_depleted,
    # resource_regenerated, plus any {"event": name} effect as
    # :mechanism_event.
    class System
      MAX_SIGNAL_DEPTH = 8

      attr_reader :engine, :world

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @channels = Hash.new { |h, k| h[k] = {}.compare_by_identity }
        @nodes = Hash.new { |h, k| h[k] = {}.compare_by_identity } # yields proto => nodes
        @regen = {}.compare_by_identity
        @users = {}.compare_by_identity                            # actor => [item (nil: the ground), position]
        @specs = {}
      end

      def start
        @specs.clear
        @engine.events.unsubscribe_owner(self)
        @engine.events.subscribe(:actor_left, owner: self) { |e| get_up(e[:actor], e[:direction] && "You get up.") }
        # nobody fights lying down
        @engine.events.subscribe(:combat_participant_joined, owner: self) { |e| get_up(e[:actor], "{yellow}You get to your feet.{x}") }
        @world.each_item { |i| attach(i) }
        self
      end

      def definitions_changed! = @specs.clear

      def attach(item)
        if (m = mech_spec(item)) && m["channel"]
          @channels[m["channel"]][item] = true
        end
        return unless (r = res_spec(item))

        @nodes[r["yields"]][item] = true
        catch_up(item, r)
      end

      def detach(item)
        if (m = mech_spec(item)) && m["channel"]
          @channels[m["channel"]].delete(item)
        end
        if (r = res_spec(item))
          @nodes[r["yields"]].delete(item)
          @regen.delete(item)&.cancel!
        end
        users_of(item).each { |a| stand(a) }
      end

      # -- specs ------------------------------------------------------------------

      def mech_spec(item) = spec_for(item, "mechanism")
      def res_spec(item) = spec_for(item, "resource")

      def spec_for(item, field)
        return nil unless item.proto_id

        key = "#{field}|#{item.proto_id}"
        return @specs[key] if @specs.key?(key)

        raw = @world.prototype(item.proto_id)&.[](field)
        @specs[key] = case raw
                      when Hash then raw
                      when String
                        defn = @engine.content.get(field.to_sym, raw)
                        defn ? content_spec(field, defn) : nil
                      end
      end

      def content_spec(field, defn)
        data = JSON.parse(JSON.generate(defn.attributes.transform_keys(&:to_s)))
        spec = field == "mechanism" ? Specs.mechanism(data) : Specs.resource(data)
        spec.merge("definition" => defn)
      rescue ValidationError, JSON::GeneratorError => e
        Log.warn("#{field} #{defn.id}: #{e.message}")
        nil
      end

      # -- mechanisms ---------------------------------------------------------------

      def mech_state(item)
        spec = mech_spec(item) or return nil
        st = item["mech"]
        st.is_a?(Hash) ? st : { "state" => spec["initial"], "hp" => spec["durability"] }.compact
      end

      def state_of(item) = mech_state(item)&.dig("state")
      def broken?(item) = mech_state(item)&.dig("broken") ? true : false

      def write_state(item, h) = (item["mech"] = h.compact)

      # The verbs an item answers to.
      def verbs(item) = mech_spec(item)&.dig("actions")&.keys || []

      # An actor operates a mechanism. Returns the message for the actor.
      def operate(actor, item, verb)
        spec = mech_spec(item) or raise ValidationError, "Nothing happens."
        action = spec["actions"][verb] or raise ValidationError, "You can't #{verb} #{item.name}."
        st = mech_state(item)
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is broken." if st["broken"]
        if !action["from"].empty? && !action["from"].include?(st["state"])
          raise ValidationError, "Nothing happens when you #{verb} #{item.name}."
        end
        if (unmet = @world.unmet_requirement(action["requires"], actor, actor.room))
          raise ValidationError, "You can't #{verb} #{item.name} (#{unmet.tr('_', ' ')})."
        end

        ev = @engine.events.publish(:before_operate, actor: actor, item: item, verb: verb, state: st["state"])
        raise ValidationError, (ev.cancel_reason || "You can't do that.") if ev.cancelled?

        msg = format_msg(action["message"] || "$n #{verb}s $o.", actor, item)
        actor.room&.broadcast(msg, except: actor)
        set_state(item, action["to"], actor: actor) if action["to"] && action["to"] != st["state"]
        @engine.events.publish(:operated, actor: actor, item: item, verb: verb)
        "You #{verb} #{item.name}." + (action["to"] ? " It is now #{state_of(item)}." : "")
      end

      # Changes state and runs that state's effects (signals to linked
      # mechanisms included, at most MAX_SIGNAL_DEPTH deep).
      def set_state(item, to, actor: nil, depth: 0)
        spec = mech_spec(item) or return
        st = mech_state(item)
        from = st["state"]
        return if from == to || !spec["states"].include?(to)

        write_state(item, st.merge("state" => to))
        @engine.events.publish(:mechanism_changed, item: item, from: from, to: to, actor: actor)
        spec["definition"]&.call(:on_change, item, from, to, @engine.api) if spec["definition"]&.hook?(:on_change)
        Array(spec.dig("effects", to)).each { |e| run_effect(item, e, actor, depth) }
      end

      def run_effect(item, e, actor, depth)
        room = item.room
        if e["exit"]
          rid, dir = e["exit"].split("/", 2)
          r = @world.room(rid) or return
          ex = r.get_exit(dir) or return
          door(r, ex, e["do"])
        elsif e["signal"]
          signal(e["signal"], e["value"].to_s, actor: actor, except: item, depth: depth)
          @engine.events.publish(:trigger_signal, name: e["signal"], value: e["value"], room: room, actor: actor, from: item)
        elsif e["condition"]
          scope = e["condition"] == "here" ? "room:#{room&.id}" : e["condition"]
          @engine.environment.set_condition(scope, e["name"], (e["intensity"] || true), seconds: e["seconds"])
        elsif e["clear"]
          scope = e["clear"] == "here" ? "room:#{room&.id}" : e["clear"]
          @engine.environment.clear_condition(scope, e["name"])
        elsif e["event"]
          @engine.events.publish(:mechanism_event, name: e["event"], item: item, actor: actor, room: room)
        elsif e["action"]
          defn = @engine.content.get(:world_action, e["action"])
          Security::Guard.section("world_action #{e['action']}") { defn.hook(:run).call(@engine.api, item, actor) } if defn&.hook?(:run)
        end
        target = e["room"] ? @world.room(e["room"]) : room
        target&.broadcast(e["message"]) if e["message"]
      rescue ValidationError => err
        Log.warn("mechanism #{item.id} effect #{e.inspect}: #{err.message}")
      end

      # Every mechanism on a channel moves to the state its `listen` gives
      # for the value, or to the state of that name.
      def signal(channel, value, actor: nil, except: nil, depth: 0)
        return if depth >= MAX_SIGNAL_DEPTH || !@channels.key?(channel)

        @channels[channel].keys.each do |other|
          next if other.equal?(except)

          ospec = mech_spec(other) or next
          target = ospec.dig("listen", value) || (ospec["states"].include?(value) ? value : nil)
          set_state(other, target, actor: actor, depth: depth + 1) if target && !broken?(other)
        end
      end

      def door(room, ex, what)
        other = @world.reverse_exit(room, ex)
        [ex, other].compact.select(&:door?).each do |side|
          case what
          when "open" then side.clear_flag("closed")
            side.clear_flag("locked")
          when "close" then side.set_flag("closed")
          when "lock" then side.set_flag("closed")
            side.set_flag("locked")
          when "unlock" then side.clear_flag("locked")
          when "toggle" then side.closed? ? side.clear_flag("closed") : side.set_flag("closed")
          end
        end
        @world.exit_changed(room, ex)
        @engine.events.publish(:door_changed, room: room, exit: ex, actor: nil)
      end

      # -- durability ------------------------------------------------------------------

      # Content packs (and builders) damage things; the engine has no combat.
      def damage(item, amount, actor: nil)
        spec = mech_spec(item) or raise ValidationError, "#{item.name} cannot be damaged."
        raise ValidationError, "#{item.name} cannot be damaged." unless spec["durability"]

        st = mech_state(item)
        return st if st["broken"]

        hp = (st["hp"] || spec["durability"]).to_i - amount.to_i
        if hp.positive?
          write_state(item, st.merge("hp" => hp))
          return mech_state(item)
        end
        destroy_mech(item, spec, st, actor)
      end

      def destroy_mech(item, spec, st, actor)
        room = item.room
        @engine.events.publish(:mechanism_broken, item: item, actor: actor, room: room)
        room&.broadcast("#{item.name.sub(/\A./, &:upcase)} breaks apart!")
        if spec["debris"] && room && @world.prototype(spec["debris"])
          debris = @world.spawn(spec["debris"], into: room)
          debris["rebuild"] = { "into" => item.proto_id, "state" => st["state"] }
          @world.destroy(item)
          return { "debris" => debris.id }
        end
        write_state(item, st.merge("hp" => 0, "broken" => true))
        mech_state(item)
      end

      # Repairs a broken (or worn) mechanism, or rebuilds a structure from
      # its debris, using up the listed items. Returns the repaired item.
      def repair(actor, item)
        if (plan = item["rebuild"]).is_a?(Hash)
          proto = @world.prototype(plan["into"]) or raise ValidationError, "Nothing can be rebuilt from #{item.name}."
          spec = spec_from_proto(proto)
          take_materials(actor, spec&.dig("repair"))
          room = item.room
          rebuilt = @world.spawn(proto.id, into: room)
          write_state(rebuilt, mech_state(rebuilt).merge("state" => plan["state"])) if mech_spec(rebuilt)
          @world.destroy(item)
          @engine.events.publish(:mechanism_repaired, item: rebuilt, actor: actor, rebuilt: true)
          return rebuilt
        end
        spec = mech_spec(item) or raise ValidationError, "#{item.name} doesn't need repairs."
        st = mech_state(item)
        raise ValidationError, "#{item.name} doesn't need repairs." unless spec["durability"] && st["hp"].to_i < spec["durability"]

        take_materials(actor, spec["repair"])
        write_state(item, st.merge("hp" => spec["durability"], "broken" => nil))
        @engine.events.publish(:mechanism_repaired, item: item, actor: actor, rebuilt: false)
        item
      end

      def spec_from_proto(proto)
        raw = proto["mechanism"]
        raw.is_a?(Hash) ? raw : (raw && (d = @engine.content.get(:mechanism, raw)) && content_spec("mechanism", d))
      end

      def take_materials(actor, repair)
        return unless repair

        if (unmet = @world.unmet_requirement(repair["requires"], actor, actor.room))
          raise ValidationError, "You can't do that yet (#{unmet.tr('_', ' ')})."
        end
        need = repair["items"] || {}
        missing = need.reject { |ref, n| actor.items.count { |i| i.proto_id == ref } >= n }
        unless missing.empty?
          raise ValidationError, "You need #{missing.map { |r, n| "#{n} x #{@world.prototype(r)&.name || r}" }.join(', ')}."
        end
        need.each { |ref, n| actor.items.select { |i| i.proto_id == ref }.first(n).each { |i| @world.destroy(i) } }
      end

      # -- furniture -------------------------------------------------------------------

      def furniture(item) = mech_spec(item)&.dig("furniture")
      def users_of(item) = @users.select { |_, (it, _)| it.equal?(item) }.keys
      def using(actor) = @users[actor]

      def use_furniture(actor, item, position)
        f = furniture(item) or raise ValidationError, "You can't #{position} on #{item.name}."
        raise ValidationError, "You can't #{position} on #{item.name}." unless f["positions"].include?(position)
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is broken." if broken?(item)

        others = users_of(item).reject { |a| a.equal?(actor) }
        raise ValidationError, "There is no room on #{item.name}." if others.size >= f["capacity"]

        not_fighting!(actor, position)
        settle(actor, item, position)
      end

      # Sits, rests or sleeps where one is, without furniture. In a
      # room with a bed (flag "bed") it is as good as furniture.
      def use_ground(actor, position)
        raise ValidationError, "You can sit, rest or sleep." unless GROUND.include?(position)

        not_fighting!(actor, position)
        settle(actor, nil, position)
      end
      GROUND = %w[sit rest sleep].freeze

      # Whether the actor could take that position on it now.
      def free_for?(item, position, actor)
        f = furniture(item) or return false
        f["positions"].include?(position) && !broken?(item) && users_of(item).count { |a| !a.equal?(actor) } < f["capacity"]
      end

      def on_ground?(actor) = (u = @users[actor]) ? u[0].nil? : false

      def stand(actor)
        was = @users.delete(actor) or return nil
        @engine.events.publish(:furniture_left, actor: actor, item: was[0], position: was[1]) if was[0]
        @engine.events.publish(:posture_changed, actor: actor, item: nil, position: nil, from: was[1])
        was
      end

      # Gone from the world (logged out, destroyed) while sitting or asleep:
      # the place is free again, and nothing keeps them. (Until 1.3.0 a bed
      # stayed taken by whoever had logged out in it.)
      def forget_user(actor)
        @users.delete(actor)
      end

      def get_up(actor, text = nil)
        return unless @users.key?(actor)

        stand(actor)
        actor.send_text(text) if text && actor.is_a?(Character)
      end

      def not_fighting!(actor, position)
        raise ValidationError, "You can't #{position} in the middle of a fight." if @engine.combat&.engaged?(actor)
      end
      private :not_fighting!

      def settle(actor, item, position)
        was = @users[actor]
        raise ValidationError, "You are already #{DOING.fetch(position, position)}." if was && was[0].equal?(item) && was[1] == position

        @users[actor] = [item, position]
        @engine.events.publish(:furniture_left, actor: actor, item: was[0], position: was[1]) if was && was[0] && !was[0].equal?(item)
        @engine.events.publish(:furniture_used, actor: actor, item: item, position: position) if item
        @engine.events.publish(:posture_changed, actor: actor, item: item, position: position, from: was && was[1])
      end
      private :settle
      DOING = { "sit" => "sitting", "rest" => "resting", "sleep" => "asleep", "stand" => "standing", "lean" => "leaning" }.freeze

      # How the room shows them: "Marla is asleep here."
      def posture_line(actor, line)
        (u = @users[actor]) && (w = DOING[u[1]]) ? line.sub(/ is here(?=[,.])/, " is #{w} here") : line
      end

      # -- resources ---------------------------------------------------------------------

      def resources = self # the same system answers resource questions (AI::Context)

      def nodes_in(room) = room ? room.items.select { |i| res_spec(i) } : []

      def quantity(node)
        spec = res_spec(node) or return 0
        st = node["res"]
        st.is_a?(Hash) ? st["q"].to_i : spec["quantity"]
      end

      def available_in?(room, yields)
        nodes_in(room).any? { |n| res_spec(n)["yields"] == yields && quantity(n).positive? }
      end

      # A node yielding `yields` with something left, preferring the
      # actor's area. Looks at a bounded sample (FIND_SAMPLE) of nodes, in
      # the area first, so the cost does not grow with the world.
      FIND_SAMPLE = 24

      def find_available(yields, near: nil)
        area = near&.area
        local = area ? @nodes[yields].keys.select { |n| n.room&.area.equal?(area) } : []
        [local, @nodes[yields].keys].each do |pool|
          sample = pool.size > FIND_SAMPLE ? pool.sample(FIND_SAMPLE) : pool
          best = sample.select { |n| n.room && quantity(n).positive? }.min_by { |n| distance(n.room, near) }
          return best if best
        end
        nil
      end

      def distance(a, b)
        return 0 unless a&.coords && b&.coords

        (a.coords[0] - b.coords[0]).abs + (a.coords[1] - b.coords[1]).abs
      end

      def season_factor(node, spec)
        return 1.0 unless spec["seasons"] && node.room

        spec["seasons"].fetch(@engine.environment.season(node.room).to_s, 1).to_f
      end

      # Takes from a node: checks requirements and the season, gives the
      # yield to the actor and starts regeneration. Returns the items.
      def harvest(actor, node)
        spec = res_spec(node) or raise ValidationError, "There is nothing to gather from #{node.name}."
        if (unmet = @world.unmet_requirement(spec["requires"], actor, actor.room || node.room))
          raise ValidationError, "You can't gather from #{node.name} (#{unmet.tr('_', ' ')})."
        end
        q = quantity(node)
        raise ValidationError, (spec["depleted"] || "#{node.name.sub(/\A./, &:upcase)} has nothing left to gather.") unless q.positive?

        factor = season_factor(node, spec)
        raise ValidationError, "Nothing can be gathered from #{node.name} this season." unless factor.positive?

        amount = [(spec["amount"] * factor).round.clamp(1, 1000), q].min
        ev = @engine.events.publish(:before_harvest, actor: actor, node: node, amount: amount)
        raise ValidationError, (ev.cancel_reason || "You can't gather that now.") if ev.cancelled?

        amount = ev[:amount].to_i.clamp(0, q)
        items = Array.new(amount) { @world.spawn(spec["yields"], into: actor, spawned_by: "harvest") }
        node["res"] = { "q" => q - amount, "t" => res_time(node, spec) }
        (node.room || actor.room)&.broadcast(format_msg(spec["message"] || "$n gathers from $o.", actor, node), except: actor)
        @engine.events.publish(:harvested, actor: actor, node: node, items: items)
        @engine.events.publish(:resource_depleted, node: node) if q - amount <= 0
        schedule_regen(node, spec)
        items
      end

      def res_time(node, spec)
        st = node["res"]
        quantity(node) >= spec["max"] || !st.is_a?(Hash) ? Time.now.to_f.round(1) : st["t"]
      end

      # Applies regeneration for the time elapsed since the last one (after
      # a restart, too) and schedules the next.
      def catch_up(node, spec)
        regen = spec["regen"] or return
        st = node["res"]
        return unless st.is_a?(Hash) && st["q"].to_i < spec["max"]

        periods = ((Time.now.to_f - st["t"].to_f) / regen["every"]).floor
        regenerate(node, spec, periods) if periods.positive?
        schedule_regen(node, spec)
      end

      def regenerate(node, spec, periods = 1)
        st = node["res"]
        return unless st.is_a?(Hash)

        add = (spec["regen"]["amount"] * periods * season_factor(node, spec)).round
        q = (st["q"].to_i + add).clamp(0, spec["max"])
        t = st["t"].to_f + (periods * spec["regen"]["every"])
        node["res"] = { "q" => q, "t" => (q >= spec["max"] ? Time.now.to_f : t).round(1) }
        @engine.events.publish(:resource_regenerated, node: node, quantity: q) if add.positive?
      end

      def schedule_regen(node, spec)
        regen = spec["regen"] or return
        return if @regen.key?(node) || quantity(node) >= spec["max"]

        st = node["res"]
        delay = [(st["t"].to_f + regen["every"]) - Time.now.to_f, 0.5].max
        @regen[node] = @engine.scheduler.after(delay, owner: node, name: "regen #{node.id}") do
          @regen.delete(node)
          next unless node.world

          regenerate(node, spec)
          schedule_regen(node, spec)
        end
      end

      def regenerating = @regen.size

      def stats
        { "channels" => @channels.count { |_, h| !h.empty? }, "resource_nodes" => @nodes.values.sum(&:size),
          "regenerating" => @regen.size, "furniture_users" => @users.size }
      end

      private

      def format_msg(text, actor, item)
        text.gsub("$n", actor.respond_to?(:name) ? actor.name : "Someone").gsub("$o", item.name)
      end
    end
  end
end
