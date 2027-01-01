# frozen_string_literal: true

module YamiMUD
  module WebUI
    # Who and what is in the room, for the occupants panel: the same people,
    # vehicles and things the room's text shows this player, each with the
    # commands that make sense for it. A command listed here is a
    # suggestion: whether it works is decided when it is sent.
    class RoomView
      MAX = 120

      def initialize(engine)
        @engine = engine
      end

      # Worth building again? When who or what is here changed, after the
      # player's own command (State#dirty!), else every few seconds, as
      # light and disguises change without anyone moving. In a crowd less
      # often: a list as long as the crowd for each of the crowd would cost
      # its square.
      def changed?(char, st, t)
        room = char.room
        crowd = [1.0, room.contents.size / 20.0].max
        st.room_due = true if st.slow_at.zero? || (sig = room.contents.map(&:object_id).hash) != st.contents
        age = t - st.room_at
        return false unless st.room_due ? crowd <= 1 || age >= 0.5 * crowd : age >= 3 * crowd

        st.contents = sig || room.contents.map(&:object_id).hash
        st.room_due = false
        st.room_at = t
        true
      end

      def payload(char)
        room = char.room
        @may = {} # (each command asked about once for the whole list)
        base = { "num" => @engine.room_num(room), "name" => ANSI.strip(room.name.to_s), "area" => room.area&.name.to_s }
        return base.merge("dark" => true, "things" => []) if dark?(room, char)

        shop = keeper(room)
        actors = people(char, room).first(MAX)
        vehicles = room.vehicles.select { |v| Targeting.visible?(v, char) }.first(MAX - actors.size)
        rows = actors.map { |a| person(char, a, shop) } + vehicles.map { |v| vehicle(char, v) }
        objects = room.items.group_by { |i| [name_of(i), i.proto_id] }.values.first([MAX - rows.size, 0].max)
        base.merge("things" => rows + objects.map { |l| object(char, l) }, "shop" => shop ? true : nil).compact
      end

      private

      def dark?(room, char)
        return false if char.session&.account&.allowed?("build")

        room.world&.environment&.dark_for?(room, char) || false
      end

      def keeper(room)
        found = @engine.gameplay&.commerce&.shop_in(room)
        found && [found[1]]
      end

      def people(char, room)
        app = appearance
        ext = room.world&.view_extension
        room.actors.reject do |a|
          a.equal?(char) || (app && !app.perceives?(char, a)) || (ext && a.aboard && ext.actor_line(a, char) == :hide)
        end
      end

      def appearance
        a = @engine.appearance
        a if a.active?
      end

      # Can the player tell what this is? (A shape in the dark or a
      # disguise not seen through is "someone", never a player or an NPC.)
      def clear?(char, a)
        app = appearance or return true
        Commands::Views.room_clear?(app, char, a, false)
      end

      def person(char, a, shop)
        app = appearance
        clear = clear?(char, a)
        known = clear && (app.nil? || app.recognized?(char, a))
        ref = Reference.of(char, a)
        c = @engine.combat
        foe = c.enabled? && c.hostile?(c.combatant_of(char), a)
        mine = clear && a.is_a?(Mobile) && @engine.companions.active? && YamiMUD.best_effort("web client: owner") { @engine.companions.owner_of(a) }.equal?(char)
        kind = if foe then "enemy"
               elsif !clear then "someone"
               elsif a.is_a?(Character) then "player"
               elsif mine || companion?(a) then "companion"
               elsif @engine.vehicles.enabled? && a.respond_to?(:vehicle_data?) && a.vehicle_data? then "mount"
               else "npc"
               end
        row = { "ref" => ref, "kind" => kind, "name" => plain(app ? app.display_name(a, char) : a.name), "known" => known, "mine" => mine || nil }
        row["short"] = plain(app.short(a, char, vague: false)) if app && clear && !known
        row["condition"] = c.condition_word(a) if clear && c.enabled? && (foe || kind == "companion")
        row["fighting"] = true if c.enabled? && c.engaged?(a)
        row["away"] = true if clear && a.is_a?(Character) && a.linkdead?
        row.merge("acts" => person_acts(char, a, kind, ref, known, shop)).compact
      end

      def companion?(a)
        @engine.companions.active? && (YamiMUD.best_effort("web client: companion") { @engine.companions.owner_of(a) } ? true : false)
      end

      def person_acts(char, a, kind, ref, known, shop)
        fighting = @engine.combat.enabled? && @engine.combat.engaged?(char)
        acts = [["Look", "look #{ref}"]]
        if %w[npc enemy].include?(kind)
          acts << ["Talk", "talk #{ref}"] if @engine.gameplay&.dialogue&.dialogue_for(a)
          acts << ["Trade", "list"] if shop&.first.equal?(a)
          acts << ["Quests", "quest"] if @engine.gameplay && !@engine.gameplay.quests.offered_by(char, a).empty?
        end
        acts << ["Consider", "consider #{ref}"] if kind != "companion"
        acts << ["Target", "target #{ref}"] if fighting && kind != "companion"
        acts << ["Attack", "attack #{ref}"] unless %w[companion player].include?(kind)
        acts.push(["Ride", "mount #{ref}"], ["Feed…", "feed #{ref} "]) if kind == "mount"
        if kind == "player"
          # these commands take a player's own name: offered only to someone
          # who knows it (not a name they gave a stranger)
          if known && (appearance.nil? || plain(appearance.display_name(a, char)) == plain(a.name))
            name = plain(a.name)
            acts.push(["Tell…", "tell #{name} "], ["Invite", "party invite #{name}"], ["Spar", "spar #{name}"], ["Duel", "duel #{name}"])
          end
          acts.push(["Trade", "trade #{ref}"], ["Give…", "give  to #{ref}"], ["Assist", "assist #{ref}"])
          acts << ["Introduce yourself", "introduce self to #{ref}"] if appearance && !known
        elsif kind == "npc"
          acts << ["Give…", "give  to #{ref}"]
        end
        allowed(char, acts)
      end

      def vehicle(char, v)
        ref = Reference.of(char, v)
        app = appearance
        aboard = @engine.vehicles.vehicle_of(char)
        acts = [["Look", "look #{ref}"]]
        acts.push(["Board", "board #{ref}"], ["Drive", "pilot #{ref}"]) unless aboard
        { "ref" => ref, "kind" => "vehicle", "name" => plain(app ? app.display_name(v, char) : v.name), "mine" => aboard.equal?(v) || nil,
          "acts" => allowed(char, acts) }.compact
      end

      def object(char, list)
        i = list.first
        ref = Reference.of(char, i)
        acts = [["Look", "look #{ref}"]]
        if i.container?
          acts << (i.closed? ? ["Open", "open #{ref}"] : ["Look inside", "look in #{ref}"])
          acts << ["Close", "close #{ref}"] unless i.closed?
          acts << ["Take all", "get all from #{ref}"] unless i.closed?
        end
        acts << ["Take", "get #{ref}"] if i.takeable?
        acts << ["Read", "read #{ref}"] if readable?(i)
        verbs(i).each do |v|
          known = @engine.commands.lookup_exact(v[/\A\S+/], "player")
          acts << [v.capitalize, known ? "#{v} #{ref}" : "operate #{ref} #{v}"]
        end
        n = list.sum { |x| Gear::ItemData.qty(x) }
        { "ref" => ref, "kind" => "object", "name" => plain(name_of(i)), "count" => n > 1 ? n : nil, "acts" => allowed(char, acts) }.compact
      end

      def readable?(i) = @engine.notes.active? && @engine.notes.written?(i)

      # What can be done with a lever, a bench: the object's own actions.
      def verbs(item)
        sys = item.world&.interactions or return []
        sys.verbs(item).first(6).map(&:to_s) + (sys.furniture(item) ? ["sit on"] : [])
      end

      def name_of(i) = @engine.gear.enabled? ? @engine.gear.shown_name(i) : i.name
      def plain(text) = ANSI.strip(text.to_s)[0, 120]

      # Only what this account's commands can do.
      def allowed(char, acts)
        role = char.session&.account&.role || "player"
        may = (@may ||= {})
        acts.select { |_, line| may.fetch(v = line[/\A\S+/]) { may[v] = @engine.commands.lookup_exact(v, role) ? true : false } }
      end
    end
  end
end
