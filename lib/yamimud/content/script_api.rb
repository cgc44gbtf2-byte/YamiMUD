# frozen_string_literal: true

module YamiMUD
  module Content
    # The stable, documented facade passed to content hooks, behaviours and
    # timers. Content code is trusted and may reach `engine` directly, but
    # using this API keeps packs insulated from engine internals.
    class ScriptAPI
      attr_reader :engine

      def initialize(engine)
        @engine = engine
      end

      def world = @engine.world
      def events = @engine.events
      def content = @engine.content
      def config(key) = @engine.config[key]
      def log(message) = Log.info("[content] #{message}")

      # -- output ------------------------------------------------------------

      def tell(character, message) = character&.send_text(message)

      def broadcast(room, message, except: nil) = room&.broadcast(message, except: except)

      def announce(message) = @engine.announce(message)

      # -- NPC actions -------------------------------------------------------

      def say(actor, message)
        room = actor.room or return
        room.broadcast("{yellow}#{actor.pn} says, '#{message}'{x}", except: actor)
        @engine.events.publish(:said, actor: actor, room: room, message: message)
      end

      def emote(actor, message)
        room = actor.room or return
        room.broadcast("#{actor.pn} #{message}", except: actor)
        @engine.events.publish(:emoted, actor: actor, room: room, message: message)
      end

      # Moves an actor through an exit, honouring closed doors and
      # :before_move vetoes. Returns true on success.
      def move(actor, direction)
        room = actor.room or return false
        ex = room.get_exit(Directions.normalize(direction))
        return false if ex.nil? || ex.closed?

        dest = world.room(ex.to) or return false
        ev = @engine.events.publish(:before_move, actor: actor, from: room, to: dest, exit: ex)
        return false if ev.cancelled?

        world.move_actor(actor, dest, direction: ex.direction)
        true
      end

      # Moves through a random open exit, staying inside the NPC's area
      # unless `roam: true`.
      def wander(npc, roam: false)
        room = npc.room or return false
        options = room.exits.values.reject(&:closed?).select do |ex|
          dest = world.room(ex.to)
          dest && (roam || dest.area.equal?(room.area))
        end
        return false if options.empty?

        move(npc, options.sample.direction)
      end

      # -- world -------------------------------------------------------------

      def spawn(proto_ref, into:) = world.spawn(proto_ref, into: into)
      def destroy(entity) = world.destroy(entity)
      def find_player(name) = world.character(name)
      def room(ref) = world.room(ref)
      def players_in(room) = room ? room.characters : []

      # -- client protocols --------------------------------------------------

      # Sends a GMCP message to a character's client, e.g.
      #   api.gmcp(char, "Char.Vitals", { "hp" => 10, "maxhp" => 20 })
      # The statistics library (RPG::Library): api.rpg.value(npc, :strength),
      # api.rpg.apply_modifier(char, stat: :speed, op: "percent", value: 10, source: "spell:haste", duration: 60)
      def rpg = @engine.rpg

      def gmcp(character, package, data = nil) = character&.session&.gmcp(package, data)

      # Pushes changed MSDP values to the character's client now.
      def msdp_update(character) = character&.session&.protocols&.msdp_update!

      # Mudlet sound/music via GMCP Client.Media (MSP over GMCP). Options per
      # Mudlet: name (required), url, type ("sound"|"music"), tag, volume,
      # fadein, fadeout, start, finish, loops, priority, continue, key.
      def media_play(character, name:, **opts) = gmcp(character, "Client.Media.Play", { "name" => name }.merge(stringify(opts)))
      def media_stop(character, **opts) = gmcp(character, "Client.Media.Stop", stringify(opts))
      def media_load(character, name:, url: nil) = gmcp(character, "Client.Media.Load", { "name" => name, "url" => url }.compact)

      # Updates Discord rich presence for Mudlet users (External.Discord.Status).
      def discord_status(character, **fields) = gmcp(character, "External.Discord.Status", stringify(fields))

      def client_info(character) = character&.session&.protocols&.info

      # -- records, money, reputation, quests (engine.gameplay) ----------------

      # Copies of builder records of a type (shops, quests, factions, events,
      # templates, or a pack's own record types): [{key, id, where, data}].
      def records(type)
        index = @engine.gameplay&.index || Gameplay::RecordIndex.new(world)
        index.all(type).map { |e| { "key" => e.key, "id" => e.id, "where" => e.where, "data" => Props.deep_copy(e.data) } }
      end

      def record(type, key)
        index = @engine.gameplay&.index || Gameplay::RecordIndex.new(world)
        e = index.get(type, key) or return nil
        { "key" => e.key, "id" => e.id, "where" => e.where, "data" => Props.deep_copy(e.data) }
      end

      def currency = @engine.gameplay&.default_currency || (@engine.config["world.currency"] || "coins").to_s
      def balance(character, cur = currency) = character.balance(cur)

      # Gives (negative: takes) money; returns false if they cannot pay.
      def pay(character, amount, cur = currency)
        n = amount.to_i
        eco = @engine.economy
        if n.positive?
          eco.issue(to: character, cur: cur, amount: n, source: "script", force: true)
        elsif n.negative?
          eco.destroy(from: character, cur: cur, amount: -n, sink: "script")
        end
        true
      rescue ValidationError
        false
      end

      def standing(character, faction) = character.standing(faction)

      # Changes standing (allies and rivals follow when gameplay is on).
      def adjust_standing(character, faction, amount, reason: :content)
        return character.adjust_reputation(faction, amount) unless @engine.gameplay

        @engine.gameplay.factions.adjust(character, faction, amount, reason: reason)[faction.to_s] || character.standing(faction)
      end

      def quest_active?(character, key) = character.quest_log["active"].key?(key.to_s)
      def quest_completions(character, key) = character.quest_log["completed"][key.to_s].to_i

      # -- autonomous NPCs (engine.brain) -------------------------------------

      def mind(npc) = @engine.brain&.mind(npc)
      def think(npc, delay = 0) = @engine.brain&.poke(npc, delay)
      def relation_id(actor) = actor.is_a?(Character) ? "c:#{actor.name.downcase}" : "n:#{actor.id}"

      def remember(npc, kind, subject, salience: 3)
        mind(npc)&.remember(kind.to_s, subject.to_s, now: Time.now.to_f, room: npc.room&.id, salience: salience)
      end

      def affinity(npc, actor) = mind(npc)&.affinity(relation_id(actor)).to_i

      def adjust_affinity(npc, actor, amount)
        mind(npc)&.relate!(relation_id(actor), affinity: amount, familiarity: 1, now: Time.now.to_f)&.dig("a")
      end

      # Marks a room dangerous for some seconds: NPCs there and next door
      # notice, and decide whether to flee or investigate.
      def danger(room, level: 1.0, seconds: 60) = @engine.brain&.danger!(room, level: level, seconds: seconds)
      def notice(room, subject, salience: 5) = @engine.brain&.notice(room, subject.to_s, salience: salience)

      # -- interactive world ----------------------------------------------------

      def mechanism_state(item) = @engine.interactions.state_of(item)
      def set_mechanism(item, state, actor: nil) = @engine.interactions.set_state(item, state.to_s, actor: actor)
      def damage(item, amount, actor: nil) = @engine.interactions.damage(item, amount, actor: actor)
      def gear = @engine.gear # equipment, crafting, sets, loot (docs/EQUIPMENT.md)
      def appearance = @engine.appearance # looks, descriptions, identity, disguises, transformations (docs/APPEARANCE.md)
      def combat = @engine.combat # combat and projectiles (docs/COMBAT.md)
      def vehicles = @engine.vehicles # mounts, vehicles and mechanical entities (docs/VEHICLES.md)
      def parties = @engine.parties # parties: members, chat, rewards, loot, instance interfaces (docs/PARTIES.md)
      def notes = @engine.notes # boards, notes, letters, journals, written items (docs/NOTES.md)
      def extraction = @engine.extraction # deposits, extraction, regeneration, machines (docs/EXTRACTION.md)
      def territories = @engine.territories # territorial claims, sovereignty, policies (docs/TERRITORY.md)
      def warfare = @engine.warfare # factions, diplomacy, wars, objectives, supplies (docs/WARFARE.md)
      def construction = @engine.construction # blueprints, projects, structures, utilities (docs/CONSTRUCTION.md)
      def achievements = @engine.achievements # records, achievements, titles, leaderboards, hall of fame (docs/ACHIEVEMENTS.md)
      def properties = @engine.properties # property ownership, real estate, leases (docs/PROPERTY.md)

      # (1.0.0) Output laid out for one viewer (docs/PRESENTATION.md#formatting):
      # api.format(player).header("Bounty board"), .table(rows, headers: [...]),
      # .kv(pairs), .bar(v, max), .section(title, lines), .notice(:warning, text)...
      # In the viewer's theme, width, character set and screen-reader mode;
      # no colour codes to write by hand. Without a viewer: plain, 80 columns.
      def format(viewer = nil)
        viewer ? @engine.presentation.format_for(viewer) : Presentation::Format.plain(width: 80)
      end
      def weather(room) = @engine.environment&.weather(room) # the weather state where a room is ("clear", "storm"...)
      def harvest(actor, node) = @engine.interactions.harvest(actor, node)
      def resource_left(node) = @engine.interactions.quantity(node)

      def set_condition(scope, name, intensity = true, seconds: nil)
        @engine.environment.set_condition(scope, name.to_s, intensity, seconds: seconds)
      end

      def condition_intensity(scope, name) = @engine.dynamics.intensity(scope, name)

      # -- timing ------------------------------------------------------------

      def after(seconds, owner: nil, &block) = @engine.scheduler.after(seconds, owner: owner, name: "content.after", &block)
      def every(seconds, owner: nil, &block) = @engine.scheduler.every(seconds, owner: owner, name: "content.every", &block)

      private

      def stringify(h) = h.to_h { |k, v| [k.to_s, v] }
    end
  end
end
