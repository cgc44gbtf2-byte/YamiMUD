# frozen_string_literal: true

module YamiMUD
  module Triggers
    # What a trigger can wait for. Each entry says which of the engine's own
    # events it listens to, what that event is about (keys a trigger can be
    # attached to), and the facts `match` can ask for. Nothing is subscribed
    # until a trigger uses it.
    #
    # Keys: "room:area:hall", "exit:area:hall/north", "item:area:lever",
    # "npc:area:guard", "companion:fen_hound", "mount:..."/"vehicle:...",
    # "structure:<blueprint>", "territory:<id>", and for every event that
    # happens in a place its "area:<key>", "zone:<key>" and "world".
    module Events
      # before: may still be refused. about: ->(bus event, engine) { Happening or nil }
      Spec = Struct.new(:id, :bus, :before, :help, :facts, :about, keyword_init: true)

      # One thing that happens: who did it, where, to what. `keys` are what
      # it is about, most particular first; the place's own are added.
      Happening = Struct.new(:actor, :room, :entity, :exit, :keys, :facts, :places, :bus, keyword_init: true)

      LIST = {}

      def self.event(id, bus, help, before: false, facts: [], &about)
        (LIST[id] ||= []) << Spec.new(id: id, bus: bus, before: before, help: help, facts: facts, about: about).freeze
      end

      # -- helpers --------------------------------------------------------------------------------------

      def self.kinds_of(entity, engine)
        case entity
        when Item then ["item:#{entity.proto_id}"]
        when Vehicle
          kind = engine.vehicles.enabled? && engine.vehicles.biological?(entity) ? "mount" : "vehicle"
          ["#{kind}:#{entity.proto_id}", "vehicle:#{entity.proto_id}"].uniq
        when Mobile
          out = []
          if engine.companions.enabled? && engine.companions.companion?(entity)
            out << "companion:#{entity.companion_data['t']}"
            out << "companion:#{entity.proto_id}"
          end
          out << "npc:#{entity.proto_id}"
        else []
        end.reject { |k| k.end_with?(":") }
      end

      def self.room_key(room) = "room:#{room.id}"
      def self.exit_key(room, ex) = "exit:#{room.id}/#{ex.direction}"

      def self.of(actor: nil, room: nil, entity: nil, exit: nil, keys: [], facts: {}, places: nil, bus: nil)
        Happening.new(actor: actor, room: room, entity: entity, exit: exit, keys: keys, facts: facts, places: places, bus: bus)
      end

      # An item's or creature's own event, in the actor's room.
      def self.thing(ev, engine, thing, actor: ev[:actor], room: nil, **facts)
        return nil unless thing

        room ||= actor.respond_to?(:room) ? actor.room : nil
        room ||= thing.room if thing.respond_to?(:room)
        keys = kinds_of(thing, engine)
        keys << room_key(room) if room
        of(actor: actor, room: room, entity: thing, keys: keys, facts: facts.transform_keys(&:to_s), bus: ev)
      end

      # -- coming and going -----------------------------------------------------------------------------

      event("before_enter", :before_move, "someone is about to come in", before: true, facts: %w[from direction]) do |e, engine|
        to = e[:to] or next
        facts = { "from" => e[:from]&.id, "direction" => e[:exit]&.direction }
        of(actor: e[:actor], room: to, entity: to, exit: e[:exit], facts: facts, bus: e,
           keys: kinds_of(e[:actor], engine) + [room_key(to)] + territories_of(engine, to, e[:from]), places: crossing(engine, to, e[:from]))
      end
      event("after_enter", :actor_entered, "someone has come in", facts: %w[from direction]) do |e, engine|
        to = e[:room] or next
        of(actor: e[:actor], room: to, entity: to, facts: { "from" => e[:from]&.id, "direction" => e[:direction] }, bus: e,
           keys: kinds_of(e[:actor], engine) + [room_key(to)] + territories_of(engine, to, e[:from]), places: crossing(engine, to, e[:from]))
      end
      event("before_leave", :before_move, "someone is about to go", before: true, facts: %w[to direction]) do |e, engine|
        from = e[:from] or next
        of(actor: e[:actor], room: from, entity: from, exit: e[:exit], facts: { "to" => e[:to]&.id, "direction" => e[:exit]&.direction }, bus: e,
           keys: kinds_of(e[:actor], engine) + [room_key(from)] + territories_of(engine, from, e[:to]), places: crossing(engine, from, e[:to]))
      end
      event("after_leave", :actor_left, "someone has gone", facts: %w[to direction]) do |e, engine|
        from = e[:room] or next
        to = e[:actor]&.room
        of(actor: e[:actor], room: from, entity: from, facts: { "to" => to&.id, "direction" => e[:direction] }, bus: e,
           keys: kinds_of(e[:actor], engine) + [room_key(from)] + territories_of(engine, from, to), places: crossing(engine, from, to))
      end
      event("before_pass", :before_move, "someone is about to go through this exit", before: true, facts: %w[to direction]) do |e, _|
        next unless e[:from] && e[:exit]

        of(actor: e[:actor], room: e[:from], entity: e[:exit], exit: e[:exit], keys: [exit_key(e[:from], e[:exit])], places: [], bus: e,
           facts: { "to" => e[:to]&.id, "direction" => e[:exit].direction })
      end
      event("after_pass", :after_move, "someone has gone through this exit", facts: %w[to direction]) do |e, _|
        next unless e[:from] && e[:exit]

        of(actor: e[:actor], room: e[:from], entity: e[:exit], exit: e[:exit], keys: [exit_key(e[:from], e[:exit])], places: [], bus: e,
           facts: { "to" => e[:to]&.id, "direction" => e[:exit].direction })
      end

      # -- doors, things, people ------------------------------------------------------------------------

      event("before_open", :before_door, "someone is about to open, close, lock or unlock this door", before: true, facts: %w[do]) do |e, _|
        next unless e[:room] && e[:exit]

        of(actor: e[:actor], room: e[:room], entity: e[:exit], exit: e[:exit], keys: [exit_key(e[:room], e[:exit]), room_key(e[:room])],
           facts: { "do" => e[:action].to_s }, bus: e)
      end
      event("after_open", :door_changed, "a door was opened, closed, locked or unlocked", facts: %w[open locked]) do |e, _|
        next unless e[:room] && e[:exit]

        of(actor: e[:actor], room: e[:room], entity: e[:exit], exit: e[:exit], keys: [exit_key(e[:room], e[:exit]), room_key(e[:room])],
           facts: { "open" => !e[:exit].closed?, "locked" => e[:exit].locked? }, bus: e)
      end
      event("before_interact", :before_operate, "someone is about to pull, press or use it", before: true, facts: %w[verb state]) do |e, engine|
        thing(e, engine, e[:item], verb: e[:verb], state: e[:state])
      end
      event("interact", :operated, "someone has pulled, pressed or used it", facts: %w[verb]) { |e, engine| thing(e, engine, e[:item], verb: e[:verb]) }
      event("interact", :furniture_used, "", facts: %w[verb]) { |e, engine| thing(e, engine, e[:item], verb: e[:position]) }
      event("talk", :talked, "someone talks to this NPC") { |e, engine| thing(e, engine, e[:npc], room: e[:room]) }
      event("examine", :examined, "someone looks at it closely", facts: %w[item npc]) do |e, engine|
        t = e[:target]
        if t.is_a?(Exit)
          next of(actor: e[:actor], room: e[:room], entity: t, exit: t, keys: [exit_key(e[:room], t)], bus: e)
        end
        next of(actor: e[:actor], room: t, entity: t, keys: [room_key(t)], bus: e) if t.is_a?(Room)

        thing(e, engine, t, room: e[:room], **proto_fact(t))
      end
      event("before_pickup", :before_get, "someone is about to pick it up", before: true, facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }
      event("pickup", :transferred, "someone has picked it up", facts: %w[item]) do |e, engine|
        thing(e, engine, e[:entity], item: e[:entity].proto_id) if e[:reason] == :get && e[:entity].is_a?(Item)
      end
      event("before_drop", :before_drop, "someone is about to drop it", before: true, facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }
      event("drop", :transferred, "someone has dropped it", facts: %w[item]) do |e, engine|
        thing(e, engine, e[:entity], item: e[:entity].proto_id) if e[:reason] == :drop && e[:entity].is_a?(Item)
      end
      event("before_equip", :before_equip, "someone is about to put it on or take it in hand", before: true, facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }
      event("equip", :item_equipped, "someone has put it on or taken it in hand", facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }
      event("before_unequip", :before_unequip, "someone is about to take it off", before: true, facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }
      event("unequip", :item_unequipped, "someone has taken it off", facts: %w[item]) { |e, engine| thing(e, engine, e[:item], item: e[:item]&.proto_id) }

      # -- fights ----------------------------------------------------------------------------------------

      event("combat_start", :combat_participant_joined, "a fight begins for it, or there") do |e, engine|
        a = e[:actor] or next
        thing(e, engine, a, actor: a, room: a.room) || of(actor: a, room: a.room, entity: a, keys: a.room ? [room_key(a.room)] : [], bus: e)
      end
      event("damaged", :combat_damage_applied, "it is hurt, or someone is hurt there", facts: %w[amount]) do |e, engine|
        t = e[:target] or next
        by = e[:act].respond_to?(:actor) ? e[:act].actor : nil
        of(actor: by, room: t.respond_to?(:room) ? t.room : nil, entity: t, facts: { "amount" => e[:amount].to_f.round }, bus: e,
           keys: kinds_of(t, engine) + (t.respond_to?(:room) && t.room ? [room_key(t.room)] : []))
      end
      event("damaged", :mechanism_broken, "") { |e, engine| thing(e, engine, e[:item], room: e[:room]) }
      event("damaged", :construction_damaged, "", facts: %w[amount type]) do |e, engine|
        structure(e, engine, amount: e[:amount].to_f.round, type: e[:type].to_s)
      end
      event("defeated", :combat_character_defeated, "it is defeated, or someone is defeated there") do |e, engine|
        t = e[:entity] or next
        by = e[:controller] || e[:by]
        r = t.respond_to?(:room) ? t.room : nil
        of(actor: by, room: r || (by.respond_to?(:room) ? by.room : nil), entity: t, bus: e,
           keys: kinds_of(t, engine) + (r ? [room_key(r)] : []), facts: proto_fact(t).transform_keys(&:to_s))
      end

      # -- work, quests, skill -----------------------------------------------------------------------------

      event("before_extract", :before_harvest, "someone is about to gather from it", before: true) { |e, engine| thing(e, engine, e[:node]) }
      event("before_extract", :before_extract, "", before: true, facts: %w[deposit activity]) { |e, engine| deposit(e, engine, e[:character]) }
      event("extract", :harvested, "someone has gathered from it", facts: %w[resource]) { |e, engine| thing(e, engine, e[:node], resource: e[:items]&.first&.proto_id) }
      event("extract", :resource_extracted, "", facts: %w[deposit resource amount]) { |e, engine| deposit(e, engine, e[:character], "resource" => e[:resource].to_s, "amount" => e[:amount]) }
      event("before_quest_complete", :before_quest_complete, "someone is about to finish a quest there", before: true, facts: %w[quest]) { |e, _| quest(e) }
      event("quest_complete", :quest_completed, "someone has finished a quest there", facts: %w[quest]) { |e, _| quest(e) }
      event("technique", :technique_used, "someone has used a technique or skill there", facts: %w[technique]) do |e, _|
        a = e[:entity]
        r = a.respond_to?(:room) ? a.room : nil
        of(actor: a, room: r, entity: r, keys: r ? [room_key(r)] : [], facts: { "technique" => e[:technique].to_s }, bus: e)
      end

      # -- the world itself ---------------------------------------------------------------------------------

      event("weather_change", :weather_changed, "the weather turns", facts: %w[from to]) do |e, engine|
        scope = e[:scope].to_s
        of(room: scope.start_with?("room:") ? engine.world.room(scope.delete_prefix("room:")) : nil, keys: [scope], bus: e,
           facts: { "from" => e[:from].to_s, "to" => e[:to].to_s }, places: wider(engine, scope))
      end
      event("hour", :game_hour, "a game hour strikes", facts: %w[hour]) { |e, _| of(keys: [:all], places: [], facts: { "hour" => e[:clock]&.hour }, bus: e) }
      event("phase", :time_phase, "dawn, day, dusk or night begins", facts: %w[phase]) { |e, _| of(keys: [:all], places: [], facts: { "phase" => e[:phase].to_s }, bus: e) }
      event("expire", :timer_finished, "a timer on it runs out", facts: %w[timer]) do |e, engine|
        o = e[:owner]
        r = o.is_a?(Room) ? o : e[:room]
        keys = o.respond_to?(:proto_id) ? kinds_of(o, engine) : []
        keys << e[:target] if e[:target]
        keys << room_key(r) if r
        of(actor: e[:actor], room: r, entity: o, keys: keys.uniq, facts: { "timer" => e[:timer] }, bus: e)
      end
      event("mechanism", :mechanism_changed, "its state changes", facts: %w[state from]) { |e, engine| thing(e, engine, e[:item], state: e[:to], from: e[:from]) }
      event("signal", :trigger_signal, "another trigger or mechanism sends this signal", facts: %w[name value]) do |e, _|
        r = e[:room]
        of(actor: e[:actor], room: r, entity: e[:from] || r, keys: r ? [room_key(r)] : [], facts: { "name" => e[:name], "value" => e[:value].to_s }, bus: e)
      end
      event("signal", :mechanism_event, "", facts: %w[name]) { |e, engine| thing(e, engine, e[:item], room: e[:room], name: e[:name]) }

      # -- companions, mounts, vehicles, structures, territories -------------------------------------------------

      event("before_board", :vehicle_boarding, "someone is about to get on or in", before: true) { |e, engine| thing(e, engine, e[:vehicle]) }
      event("board", :boarded, "someone has got on or in") { |e, engine| thing(e, engine, e[:vehicle]) }
      event("summon", :entity_summoned, "a companion is called") { |e, engine| thing(e, engine, e[:entity], actor: e[:by]) }
      event("built", :construction_completed, "a structure is finished") { |e, engine| structure(e, engine) }
      CAPTURED = lambda do |e, _|
        of(actor: e[:by].is_a?(Entity) ? e[:by] : nil, keys: ["territory:#{e[:territory]}"], places: [], facts: { "by" => e[:controller].to_s }, bus: e)
      end
      event("captured", :territory_claimed, "a territory changes hands (claimed, granted or taken in war)", facts: %w[by], &CAPTURED)
      event("captured", :territory_transferred, "", facts: %w[by], &CAPTURED)

      def self.proto_fact(t)
        return {} unless t.respond_to?(:proto_id) && t.proto_id

        t.is_a?(Item) ? { item: t.proto_id } : { npc: t.proto_id }
      end

      def self.quest(e)
        r = e[:actor]&.room
        of(actor: e[:actor], room: r, entity: r, keys: ["quest:#{e[:quest]}"] + (r ? [room_key(r)] : []), facts: { "quest" => e[:quest].to_s }, bus: e)
      end

      def self.deposit(e, engine, who, extra = {})
        r = e[:room] ? engine.world.room(e[:room].respond_to?(:id) ? e[:room].id : e[:room]) : who&.room
        of(actor: who, room: r, entity: r, keys: ["deposit:#{e[:deposit]}"] + (r ? [room_key(r)] : []), bus: e,
           facts: { "deposit" => e[:deposit].to_s, "activity" => e[:activity].to_s }.merge(extra).reject { |_, v| v.to_s.empty? })
      end

      def self.structure(e, engine, **facts)
        st = engine.construction.structure(e[:structure]) or return nil
        r = engine.world.room(Array(st["rooms"]).first || st["site"])
        of(actor: e[:by].is_a?(Entity) ? e[:by] : nil, room: r, entity: r, bus: e, facts: facts.transform_keys(&:to_s),
           keys: ["structure:#{st['blueprint']}", "structure:#{st['id']}"] + (r ? [room_key(r)] : []))
      end

      # Areas and zones hear of coming and going only when their border is
      # crossed, not at every step inside.
      def self.crossing(engine, here, other)
        mine = places_of(engine, here)
        other ? mine - places_of(engine, other) : mine
      end

      def self.territories_of(engine, here, other)
        t = engine.territories
        return [] unless t.enabled?

        mine = t.at(here).map { |h| "territory:#{h.id}" }
        other ? mine - t.at(other).map { |h| "territory:#{h.id}" } : mine
      end

      def self.places_of(engine, room)
        area = room&.area or return []
        ["area:#{area.key}"] + engine.world.zone_chain(area).map { |z| "zone:#{z.key}" } + ["world"]
      end

      # Where weather of a region (an area, a zone) is felt besides itself.
      def self.wider(engine, scope)
        kind, key = scope.split(":", 2)
        case kind
        when "area" then (a = engine.world.areas[key]) ? engine.world.zone_chain(a).map { |z| "zone:#{z.key}" } + ["world"] : ["world"]
        else ["world"]
        end
      end

      LIST.freeze

      def self.known?(id) = LIST.key?(id.to_s)
      def self.before?(id) = LIST[id.to_s]&.first&.before == true
      def self.help(id) = LIST[id.to_s]&.first&.help.to_s
      def self.facts(id) = Array(LIST[id.to_s]).flat_map(&:facts).uniq
    end
  end
end
