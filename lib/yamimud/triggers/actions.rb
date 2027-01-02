# frozen_string_literal: true

module YamiMUD
  module Triggers
    # What triggers and timers can do: a fixed list of actions, written as
    # text ("give ad_catalog:water_cell 2") or as objects
    # ({"do": "give", "item": "ad_catalog:water_cell", "count": 2}). Nothing
    # here runs Ruby a builder wrote; `run` calls a hook a content pack
    # registered under a name.
    #
    # Two sorts: what gives, takes or records something happens first, all
    # of it or none (an economy unit: money, goods, standing, flags and
    # passes go back if a later one is refused). Words, doors, weather of a
    # place, creatures, signals and timers follow once that has succeeded.
    module Actions
      MAX = 16
      MAX_TEXT = 500

      Kind = Struct.new(:id, :usage, :help, :unit, :before, :actor, :reward, :read, :check, :ready, :run, :say, keyword_init: true)
      LIST = {}

      # What an action is carried out with.
      Run = Struct.new(:engine, :actor, :room, :entity, :exit, :by, :where, :system, keyword_init: true) do
        def world = engine.world
        def who = actor.is_a?(Character) ? actor : nil

        # $n who did it, $o what it is about, $r the room.
        def words(text)
          text.to_s.gsub("$n", actor.respond_to?(:name) ? actor.name : "Someone")
              .gsub("$o", entity.respond_to?(:name) ? entity.name.to_s : "it").gsub("$r", room&.name.to_s)
        end
      end

      def self.action(id, usage, help, unit: false, before: false, actor: false, reward: false, read: nil, check: nil, ready: nil, say: nil, &run)
        LIST[id] = Kind.new(id: id, usage: usage, help: help, unit: unit, before: before, actor: actor, reward: reward,
                            read: read, check: check, ready: ready, say: say, run: run).freeze
      end

      # -- reading --------------------------------------------------------------------------------------

      # A list as a builder wrote it -> a list of objects, each checked.
      # Text holds several actions separated by "|" or by lines. area: where
      # short ids ("hall", "lamp") belong; :any leaves them as they are.
      def self.parse(source, area: nil)
        was = Thread.current[:yamimud_actions_area]
        Thread.current[:yamimud_actions_area] = area
        read_list(source)
      ensure
        Thread.current[:yamimud_actions_area] = was
      end

      # "lamp" -> "town:lamp" for an action of the area town.
      def self.full(ref)
        ref = ref.to_s.downcase
        return ref if ref.include?(":") || ref.empty?

        area = Thread.current[:yamimud_actions_area]
        area.is_a?(String) ? ID.qualify(ref, area) : ref
      end

      def self.ref?(ref) = ID.ref?(ref) || (Thread.current[:yamimud_actions_area] == :any && ID.key?(ref))

      def self.read_list(source)
        list = case source
               when nil then []
               when String
                 t = source.strip
                 t.start_with?("[", "{") ? Array(json(t)).then { |x| x.is_a?(Hash) ? [x] : x } : t.split(/\s*(?:\||\n)\s*/).reject(&:empty?)
               when Array then source
               when Hash then [source]
               else raise ValidationError, "actions are a list"
               end
        list = [list] if list.is_a?(Hash)
        raise ValidationError, "at most #{MAX} actions" if list.size > MAX

        list.map { |a| one(a) }
      end

      def self.json(text)
        v = JSON.parse(text, max_nesting: 8)
        v.is_a?(Hash) ? [v] : v
      rescue JSON::ParserError
        raise ValidationError, "the actions are not valid JSON"
      end

      def self.one(source)
        source = json(source).first if source.is_a?(String) && source.lstrip.start_with?("{")
        h = case source
            when Hash then source.transform_keys(&:to_s)
            when String
              word, rest = source.strip.split(/\s+/, 2)
              k = kind!(word)
              { "do" => k.id }.merge(k.read ? k.read.call(rest.to_s) : {})
            else raise ValidationError, "an action is text or an object"
            end
        k = kind!(h["do"])
        h = { "do" => k.id }.merge(h.except("do").compact)
        bad = h.keys - (["do"] + fields(k))
        raise ValidationError, "#{k.id} has no field #{bad.first} (#{fields(k).join(', ')})" unless bad.empty?

        k.check&.call(h)
        Props.check!(h)
      end

      def self.kind!(word)
        LIST[word.to_s.downcase] or
          raise ValidationError, "there is no action '#{word}' (#{LIST.keys.join(', ')})"
      end

      FIELDS = Hash.new { |h, k| h[k] = k.usage.scan(/<([a-z_]+)>/).flatten.uniq.freeze }
      def self.fields(kind) = FIELDS[kind] + Array(EXTRA[kind.id])
      EXTRA = { "message" => %w[to about], "tell" => %w[about], "announce" => %w[about], "condition" => %w[scope], "clear" => %w[scope], "spawn" => %w[room], "remove" => %w[room] }.freeze

      # An action as text again.
      def self.write(h)
        k = LIST[h["do"]] or return h.to_json
        extra = Array(EXTRA[k.id]).select { |f| h[f] }
        return JSON.generate(h) unless extra.empty?

        ([k.id] + FIELDS[k].filter_map { |f| h[f]&.to_s }).join(" ")
      end

      # -- helpers of the list ---------------------------------------------------------------------------

      def self.text_of(h)
        t = h["text"].to_s.strip
        raise ValidationError, "#{h['do']} needs words" if t.empty?
        raise ValidationError, "#{h['do']}: at most #{MAX_TEXT} characters" if t.length > MAX_TEXT
        raise ValidationError, "#{h['do']}: about is one of #{Presentation::Categories::LIST.keys.join(', ')}" if h["about"] && !Presentation::Categories::LIST.key?(h["about"])
      end

      def self.ref!(h, key)
        v = full(h[key])
        raise ValidationError, "#{h['do']} needs #{key} as area:key" unless ref?(v)

        h[key] = v
      end

      def self.id!(h, key)
        v = h[key].to_s.downcase
        raise ValidationError, "#{h['do']}: #{key} is an identifier" unless Attributes::ID.match?(v)

        h[key] = v
      end

      def self.int!(h, key, min, max, default = nil)
        v = h[key].nil? || h[key] == "" ? default : Integer(h[key].to_s, exception: false)
        raise ValidationError, "#{h['do']}: #{key} is a whole number from #{min} to #{max}" unless v&.between?(min, max)

        h[key] = v
      end

      def self.seconds!(h, key = "seconds", required: false)
        return if (h[key].nil? || h[key] == "") && !required

        v = Float(h[key].to_s, exception: false)
        raise ValidationError, "#{h['do']}: #{key} is 1 to #{365 * 86_400}" unless v&.between?(1, 365 * 86_400)

        h[key] = v == v.to_i ? v.to_i : v
      end

      def self.door!(h)
        room, dir = h["exit"].to_s.downcase.split("/", 2)
        room = full(room)
        raise ValidationError, "#{h['do']} needs an exit as area:room/direction" unless dir && ref?(room)

        h["exit"] = "#{room}/#{dir}"
      end

      def self.scope!(h)
        return if h["scope"].nil? || %w[room area].include?(h["scope"]) || h["scope"].to_s.match?(/\A(room|area|zone):[a-z0-9_:]+\z/)

        raise ValidationError, "#{h['do']}: scope is room, area, or room:<id>, area:<key>, zone:<key>"
      end

      def self.scope_of(run, h)
        case h["scope"]
        when nil, "room" then run.room && "room:#{run.room.id}"
        when "area" then run.room&.area && "area:#{run.room.area.key}"
        else h["scope"]
        end
      end

      def self.place(run, h) = h["room"] ? run.world.room(h["room"]) : run.room
      def self.proto(run, ref) = run.world.prototype(ref)
      def self.name_of(run, ref) = proto(run, ref)&.name || ref
      def self.words_of(key) = ->(rest) { { key => rest } }

      def self.tail(*keys)
        lambda do |rest|
          parts = rest.split(/\s+/)
          raise ValidationError, "too much after #{keys.join(' ')}" if parts.size > keys.size

          keys.zip(parts).to_h.compact
        end
      end

      # -- words -----------------------------------------------------------------------------------------

      AUDIENCE = %w[room others actor area zone world].freeze
      action("message", "message <text>", "everyone in the room reads it ($n who did it, $o what it is about)", before: true,
             read: words_of("text"), check: lambda { |h|
               text_of(h)
               next if h["to"].nil? || AUDIENCE.include?(h["to"]) || ID.ref?(h["to"].to_s)

               raise ValidationError, "message: to is #{AUDIENCE.join(', ')} or a room"
             }, say: ->(_, h) { "say to #{h['to'] || 'the room'}: #{h['text']}" }) do |r, h|
        text = r.words(h["text"])
        to = h["to"] || "room"
        case to
        when "room" then r.room&.broadcast(text)
        when "others" then r.room&.broadcast(text, except: r.actor)
        when "actor" then r.who&.send_text(text)
        when "area" then r.room&.area&.rooms&.each_value { |x| x.broadcast(text) if x.any_character? }
        when "zone" then Actions.zone_rooms(r) { |x| x.broadcast(text) if x.any_character? }
        when "world" then r.world.players.each { |c| c.send_text(text) }
        else r.world.room(to)&.broadcast(text)
        end
      end
      action("tell", "tell <text>", "only the one who did it reads it", before: true, read: words_of("text"), check: ->(h) { text_of(h) },
             say: ->(_, h) { "tell them: #{h['text']}" }) { |r, h| r.who&.send_text(r.words(h["text"])) }
      action("announce", "announce <text>", "everyone in the area reads it", read: words_of("text"), check: ->(h) { text_of(h) },
             say: ->(_, h) { "say in the whole area: #{h['text']}" }) do |r, h|
        LIST["message"].run.call(r, { "to" => "area", "text" => h["text"] })
      end

      def self.zone_rooms(run)
        key = run.room&.area&.parent or return
        run.world.areas.each_value { |a| a.rooms.each_value { |x| yield x } if run.world.zone_chain(a).any? { |z| z.key == key } }
      end

      # -- giving and taking --------------------------------------------------------------------------------

      action("take", "take <item> <count>", "takes that from them; without it, nothing of the whole list happens", unit: true, actor: true,
             read: tail("item", "count"), check: ->(h) { ref!(h, "item") && int!(h, "count", 1, 1000, 1) },
             ready: ->(r, h) { "you have no #{name_of(r, h['item'])}#{" (#{h['count']} are needed)" if h['count'] > 1}" if Conditions::Kinds.count_items(r, h["item"]) < h["count"] },
             say: ->(r, h) { "take #{h['count']} x #{name_of(r, h['item'])} from them" }) do |r, h|
        r.engine.economy.after_commit { Actions.use_up(r, h["item"], h["count"]) }
      end
      action("charge", "charge <amount>", "takes that much money from them; without it, nothing of the whole list happens", unit: true, actor: true,
             read: tail("amount"), check: ->(h) { int!(h, "amount", 1, 1_000_000_000) },
             ready: ->(r, h) { "you can't afford it (#{r.engine.economy.fmt(r.engine.economy.default_currency, h['amount'])})" if r.actor.balance(r.engine.economy.default_currency) < h["amount"] },
             say: ->(r, h) { "charge them #{r.engine.economy.fmt(r.engine.economy.default_currency, h['amount'])}" }) do |r, h|
        eco = r.engine.economy
        eco.charge(r.actor, eco.default_currency, h["amount"], sink: "trigger", meta: { "trigger" => r.by })
      end
      action("give", "give <item> <count>", "gives them that", unit: true, actor: true, reward: true,
             read: tail("item", "count"), check: ->(h) { ref!(h, "item") && int!(h, "count", 1, 100, 1) },
             ready: ->(r, h) { "there is no #{h['item']}" unless proto(r, h["item"]) },
             say: ->(r, h) { "give them #{h['count']} x #{name_of(r, h['item'])}" }) do |r, h|
        h["count"].times do
          item = r.world.spawn(h["item"], into: r.actor, spawned_by: "trigger:#{r.by}")
          r.engine.economy.on_rollback { r.world.destroy(item) if item.world }
        end
      end
      action("pay", "pay <amount>", "gives them money", unit: true, actor: true, reward: true, read: tail("amount"),
             check: ->(h) { int!(h, "amount", 1, 1_000_000) },
             say: ->(r, h) { "pay them #{r.engine.economy.fmt(r.engine.economy.default_currency, h['amount'])}" }) do |r, h|
        eco = r.engine.economy
        eco.issue(to: r.actor, cur: eco.default_currency, amount: h["amount"], source: "trigger", meta: { "trigger" => r.by })
      end
      action("standing", "standing <faction> <amount>", "raises or lowers their standing with a faction", unit: true, actor: true, reward: true,
             read: tail("faction", "amount"), check: ->(h) { id!(h, "faction") && int!(h, "amount", -1000, 1000) },
             say: ->(r, h) { "change their standing with #{Gear::Conditions.faction_name(r.engine, h['faction'])} by #{h['amount']}" }) do |r, h|
        was = r.actor.reputation.dup
        r.engine.economy.on_rollback { r.actor.restore_reputation(was) }
        r.engine.gameplay&.factions&.adjust(r.actor, h["faction"], h["amount"], reason: :trigger)
      end
      action("flag", "flag <flag>", "sets a flag on them", unit: true, actor: true, read: tail("flag"), check: ->(h) { id!(h, "flag") },
             say: ->(_, h) { "set the flag #{h['flag']} on them" }) do |r, h|
        next if r.actor.flag?(h["flag"])

        r.actor.set_flag(h["flag"])
        r.engine.economy.on_rollback { r.actor.clear_flag(h["flag"]) }
      end
      action("unflag", "unflag <flag>", "takes a flag off them", unit: true, actor: true, read: tail("flag"), check: ->(h) { id!(h, "flag") },
             say: ->(_, h) { "take the flag #{h['flag']} off them" }) do |r, h|
        next unless r.actor.flag?(h["flag"])

        r.actor.clear_flag(h["flag"])
        r.engine.economy.on_rollback { r.actor.set_flag(h["flag"]) }
      end
      action("pass", "pass <id> <seconds>", "lets them do what asks for pass:<id>, for a while (or for good)", unit: true, actor: true,
             read: tail("id", "seconds"), check: ->(h) { id!(h, "id") && seconds!(h) },
             say: ->(_, h) { "give them the pass #{h['id']}#{" for #{h['seconds']} s" if h['seconds']}" }) do |r, h|
        was = r.system.pass_until(r.actor, h["id"])
        r.system.grant_pass(r.actor, h["id"], h["seconds"])
        r.engine.economy.on_rollback { r.system.restore_pass(r.actor, h["id"], was) }
      end
      action("revoke", "revoke <id>", "takes that pass away", unit: true, actor: true, read: tail("id"), check: ->(h) { id!(h, "id") },
             say: ->(_, h) { "take the pass #{h['id']} away" }) do |r, h|
        was = r.system.pass_until(r.actor, h["id"])
        r.system.revoke_pass(r.actor, h["id"])
        r.engine.economy.on_rollback { r.system.restore_pass(r.actor, h["id"], was) }
      end

      def self.use_up(run, ref, count)
        left = count
        run.actor.items.select { |i| i.proto_id == ref }.each do |item|
          break unless left.positive?

          n = Gear::ItemData.qty(item)
          if n > left
            run.world.destroy(run.engine.gear.split_stack(item, left))
            left = 0
          else
            run.world.destroy(item)
            left -= n
          end
        end
      end

      # -- the place -------------------------------------------------------------------------------------------

      %w[open close lock unlock toggle].each do |verb|
        action(verb, "#{verb} <exit>", "#{verb}s a door, from both sides", read: tail("exit"), check: ->(h) { door!(h) },
               say: ->(_, h) { "#{verb} #{h['exit']}" }) do |r, h|
          id, dir = h["exit"].split("/", 2)
          room = r.world.room(id)
          ex = room&.get_exit(dir) or raise ValidationError, "no exit #{h['exit']}"
          r.engine.interactions.door(room, ex, verb)
        end
      end
      action("passage", "passage <exit> <to> <seconds>", "a way opens for so long, where there is none", read: tail("exit", "to", "seconds"),
             check: ->(h) { door!(h) && ref!(h, "to") && (seconds!(h, required: true) || true) },
             ready: ->(r, h) { "there is no room #{h['to']}" unless r.world.room(h["to"]) },
             say: ->(r, h) { "open a way #{h['exit'].split('/').last} from #{h['exit'].split('/').first} to #{r.world.room(h['to'])&.name || h['to']} for #{h['seconds']} s" }) do |r, h|
        id, dir = h["exit"].split("/", 2)
        room = r.world.room(id) or raise ValidationError, "no room #{id}"
        was = room.get_exit(dir)
        next if was && !was.temporary? # (there is a way already: it stays as it is)

        room.remove_exit(was.direction) if was
        ex = r.world.link_temporary(room, dir, h["to"], seconds: h["seconds"])
        ex.parting = ""
      end
      action("state", "state <item> <state>", "puts a mechanism in the room (or 'self') into a state", read: tail("item", "state"),
             check: ->(h) { (h["item"] == "self" || ref!(h, "item")) && id!(h, "state") },
             say: ->(_, h) { "put #{h['item']} into the state #{h['state']}" }) do |r, h|
        list = h["item"] == "self" ? [r.entity] : Array(r.room&.items).select { |i| i.proto_id == h["item"] }
        list.grep(Item).each { |i| r.engine.interactions.set_state(i, h["state"], actor: r.actor) }
      end
      action("signal", "signal <name> <value>", "tells mechanisms on that channel, and triggers waiting for the signal", read: tail("name", "value"),
             check: ->(h) { id!(h, "name") }, say: ->(_, h) { "send the signal #{h['name']} #{h['value']}".strip }) do |r, h|
        r.engine.interactions&.signal(h["name"], h["value"].to_s, actor: r.actor, except: r.entity)
        r.engine.events.publish(:trigger_signal, name: h["name"], value: h["value"], room: r.room, actor: r.actor, from: r.entity)
      end
      action("condition", "condition <name> <seconds> <intensity>", "marks the room (or scope: area) as flooded, dark, alarmed, ...", read: tail("name", "seconds", "intensity"),
             check: ->(h) { id!(h, "name") && (seconds!(h) || true) && scope!(h) }, say: ->(r, h) { "mark #{scope_of(r, h) || 'the place'} as #{h['name']}#{" for #{h['seconds']} s" if h['seconds']}" }) do |r, h|
        s = scope_of(r, h) and r.engine.environment.set_condition(s, h["name"], h["intensity"] ? h["intensity"].to_f : true, seconds: h["seconds"])
      end
      action("clear", "clear <name>", "takes such a mark away", read: tail("name"), check: ->(h) { id!(h, "name") && scope!(h) },
             say: ->(r, h) { "clear #{h['name']} from #{scope_of(r, h) || 'the place'}" }) do |r, h|
        s = scope_of(r, h) and r.engine.environment.clear_condition(s, h["name"])
      end
      action("spawn", "spawn <proto> <limit>", "an NPC or thing appears in the room, at most so many at a time", read: tail("proto", "limit"),
             check: ->(h) { ref!(h, "proto") && int!(h, "limit", 1, 20, 1) && (h["room"].nil? || ref!(h, "room")) },
             ready: ->(r, h) { "there is no #{h['proto']}" unless proto(r, h["proto"]) }, say: ->(r, h) { "bring #{name_of(r, h['proto'])} there (at most #{h['limit']})" }) do |r, h|
        room = place(r, h) or next
        tag = "trigger:#{r.by}@#{room.id}" # (so many of this trigger's for each room)
        r.world.spawn(h["proto"], into: room, spawned_by: tag) if r.world.spawned_count(tag) < h["limit"] && r.world.spawn_allowed?(h["proto"])
      end
      action("remove", "remove <proto>", "those this trigger's spawn brought, or the things lying there, go away", read: tail("proto"),
             check: ->(h) { ref!(h, "proto") && (h["room"].nil? || ref!(h, "room")) }, say: ->(r, h) { "take #{name_of(r, h['proto'])} away" }) do |r, h|
        room = place(r, h)
        Array(room&.contents).select { |e| !e.is_a?(Character) && e.respond_to?(:proto_id) && e.proto_id == h["proto"] && e.spawned_by.to_s.start_with?("trigger:") }.each { |e| r.world.destroy(e) }
      end
      action("resource", "resource <resource> <amount>", "restores (+) or takes (-) health, energy and the like; never below 1", actor: true,
             read: tail("resource", "amount"), check: ->(h) { id!(h, "resource") && int!(h, "amount", -100_000, 100_000) },
             say: ->(_, h) { "change their #{h['resource']} by #{h['amount']}" }) do |r, h|
        rpg = r.engine.rpg
        next unless rpg.resources? && h["amount"] != 0

        have = rpg.resource_value(r.actor, h["resource"]).to_f
        if h["amount"].positive? then rpg.restore(r.actor, h["resource"], h["amount"], reason: "trigger")
        else
          take = [h["amount"].abs, have - 1].min
          rpg.consume(r.actor, h["resource"], take, partial: true, reason: "trigger") if take.positive?
        end
      end

      # -- timers and packs ---------------------------------------------------------------------------------------

      action("start", "start <timer> <seconds>", "starts a timer (again)", read: tail("timer", "seconds"), check: ->(h) { (h["timer"] = h["timer"].to_s.downcase) && timer!(h) && (seconds!(h) || true) },
             say: ->(_, h) { "start the timer #{h['timer']}#{" for #{h['seconds']} s" if h['seconds']}" }) do |r, h|
        r.engine.timers.start_timer(near(r, h["timer"]), owner: r.entity || r.room, room: r.room, actor: r.who, seconds: h["seconds"])
      end
      { "stop" => "ends a timer without what it would have done", "pause" => "holds a timer where it is", "resume" => "lets a held timer go on" }.each do |verb, help|
        action(verb, "#{verb} <timer>", help, read: tail("timer"), check: ->(h) { (h["timer"] = h["timer"].to_s.downcase) && timer!(h) },
               say: ->(_, h) { "#{verb} the timer #{h['timer']}" }) do |r, h|
          r.engine.timers.public_send("#{verb}_timer", near(r, h["timer"]), owner: r.entity || r.room)
        end
      end
      action("event", "event <name>", "tells content packs (:mechanism_event)", read: tail("name"), check: ->(h) { id!(h, "name") },
             say: ->(_, h) { "tell the content packs: #{h['name']}" }) do |r, h|
        r.engine.events.publish(:mechanism_event, name: h["name"], item: r.entity.is_a?(Item) ? r.entity : nil, actor: r.actor, room: r.room)
      end
      action("run", "run <hook>", "a content pack's world_action of that name", read: tail("hook"), check: ->(h) { id!(h, "hook") },
             ready: ->(r, h) { "no pack has a world_action #{h['hook']}" unless r.engine.content.get(:world_action, h["hook"])&.hook?(:run) },
             say: ->(_, h) { "run the pack's #{h['hook']}" }) do |r, h|
        defn = r.engine.content.get(:world_action, h["hook"])
        Security::Guard.section("world_action #{h['hook']}") { defn.hook(:run).call(r.engine.api, r.entity || r.room, r.actor) }
      end

      # A timer's whole id: one of the trigger's own area comes first.
      def self.near(run, id) = run.engine.timers.definition(id, near: run.where)&.id || id

      def self.timer!(h)
        raise ValidationError, "#{h['do']}: '#{h['timer']}' is not a timer id" unless Attributes::ID.match?(h["timer"]) || ID.ref?(h["timer"])

        true
      end

      LIST.freeze

      # -- carrying out --------------------------------------------------------------------------------------------

      # Everything or nothing: what cannot be done is found out before
      # anything is, and what fails half way is put back. Raises
      # ValidationError with words for the player.
      def self.perform(list, run)
        ready!(list, run)
        units, rest = list.partition { |h| LIST[h["do"]].unit }
        unless units.empty?
          Presentation::Categories.about("loot") { run.engine.economy.atomic { units.each { |h| LIST[h["do"]].run.call(run, h) } } }
        end
        rest.each { |h| Presentation::Categories.about(h["about"] || "environment") { LIST[h["do"]].run.call(run, h) } }
        true
      end

      def self.ready!(list, run)
        list.each do |h|
          k = LIST[h["do"]]
          raise NoActor, "#{k.id} needs a player" if k.actor && run.who.nil?

          why = k.ready&.call(run, h) and raise ValidationError, "#{why.sub(/\A./, &:upcase)}."
        end
      end

      # There is no player to give to or take from: nothing to tell anyone.
      class NoActor < ValidationError; end

      # What the list would do, in words, for previews. Changes nothing.
      def self.describe(list, run)
        list.map do |h|
          k = LIST[h["do"]]
          words = k.say ? k.say.call(run, h) : write(h)
          words = run.words(words)
          why = k.actor && run.who.nil? ? "needs a player" : YamiMUD.best_effort("trigger preview") { k.ready&.call(run, h) }
          why ? "#{words} {red}(not possible: #{why}){x}" : words
        end
      end
    end
  end
end
