# frozen_string_literal: true

module YamiMUD
  module Conditions
    # Who and where a condition is asked about. Everything but the engine may
    # be nil (a place has no actor at night; a quest has no exit).
    Context = Struct.new(:engine, :actor, :room, :entity, :exit, :npc, :dialogue, :event, keyword_init: true) do
      def world = engine.world
      def place = room || (actor.respond_to?(:room) ? actor.room : nil)
      def person? = actor.is_a?(Character)
    end

    # One kind of condition. `quiet` ones are never named to players: they
    # are told only that something is missing. `test` returns true/false, or
    # [true/false, words for what is asked].
    Kind = Struct.new(:id, :usage, :help, :quiet, :check, :test, :pack, keyword_init: true)

    # The engine's own kinds. Questions other systems already answer are
    # passed on to them (Gear::Conditions, movement, dialogue, environments),
    # so a requirement means the same wherever it is written.
    module Kinds
      NUMBER = /\A(?<ref>[a-z0-9_:.\/]*)(?<op>>=|<=|=|>|<)(?<n>-?\d+(?:\.\d+)?)%?\z/
      OPS = { ">=" => :>=, "<=" => :<=, ">" => :>, "<" => :<, "=" => :== }.freeze
      OP_WORDS = { ">=" => "", "<=" => "at most ", ">" => "more than ", "<" => "less than ", "=" => "exactly " }.freeze

      module_function

      def compare(have, op, n) = have.to_f.public_send(OPS.fetch(op), n.to_f)
      def split(value) = (m = NUMBER.match(value)) ? [m[:ref], m[:op], m[:n].to_f] : [value, nil, nil]
      def fmt(n) = n.to_f == n.to_f.round ? n.to_f.round.to_s : n.to_f.round(1).to_s
      def words(id) = id.to_s.split(":").last.to_s.tr("_", " ")

      def ident!(value, what)
        raise ValidationError, "#{what}: '#{value}' is not an identifier" unless Attributes::ID.match?(value.to_s) || ID.ref?(value.to_s)
      end

      def ref!(value, what)
        raise ValidationError, "#{what}: write the whole id, area:key, not '#{value}'" unless ID.ref?(value.to_s)
      end

      def numbered!(value, what, ref: true)
        m = NUMBER.match(value) or raise ValidationError, "write #{what}"
        raise ValidationError, "write #{what}" if ref && m[:ref].empty?
      end

      # Passed on to Gear::Conditions: [met, its own words].
      def gear(c, cond) = Gear::Conditions.check(c.engine, c.actor, cond, room: c.place)

      # A number the actor has, compared; `have` may be nil (none at all).
      def measured(have, op, n, name)
        ok = !have.nil? && compare(have, op || ">", op ? n : 0)
        [ok, "#{name}#{" #{OP_WORDS.fetch(op)}#{fmt(n)}" if op}#{have.nil? ? '' : " (you have #{fmt(have)})"}"]
      end

      def proto_name(c, ref)
        name = c.world.prototype(ref)&.name
        name.to_s.empty? ? words(ref) : name
      end

      def count_items(c, ref)
        return 0 unless c.actor.respond_to?(:items)

        c.actor.items.select { |i| i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }
      end

      LIST = []

      def self.kind(id, usage, help, quiet: false, check: nil, &test)
        LIST << Kind.new(id: id, usage: usage, help: help, quiet: quiet, check: check, test: test, pack: nil).freeze
      end

      # -- what one is and can ------------------------------------------------------------------------

      kind("stat", "stat:<statistic>>=<n>", "a statistic, as it is now", check: ->(v) { numbered!(v, "stat:<statistic>>=<n>") }) do |c, v|
        ref, op, n = Kinds.split(v)
        rpg = c.engine.rpg
        st = rpg.enabled? ? rpg.defs.find(ref) : nil
        have = st && c.actor ? YamiMUD.best_effort("condition: stat") { rpg.value(c.actor, st.id, :effective) } : nil
        Kinds.measured(have, op, n, st&.name || Kinds.words(ref))
      end

      SKILL = lambda do |c, v|
        ref, op, n = Kinds.split(v)
        rpg = c.engine.rpg
        st = rpg.enabled? && rpg.skills? ? rpg.defs.find_skill(ref) : nil
        have = st && c.actor ? rpg.skill_value(c.actor, st.id) : nil
        next [!have.nil?, st&.name || Kinds.words(ref)] unless op

        Kinds.measured(have&.floor, op, n, st&.name || Kinds.words(ref))
      end
      kind("skill", "skill:<skill>[>=<n>]", "a skill or proficiency: has it, or has that much of it", check: ->(v) { ident!(split(v)[0], "skill") }, &SKILL)
      kind("proficiency", "proficiency:<id>[>=<n>]", "the same as skill", check: ->(v) { ident!(split(v)[0], "proficiency") }, &SKILL)

      kind("knows", "knows:<technique>", "a technique they have learned", check: ->(v) { ident!(v, "knows") }) { |c, v| Kinds.gear(c, { "knows" => v }) }

      kind("resource", "resource:<resource>>=<n>[%]", "health, energy and the like: the value, or a percentage of the most one can have",
           check: ->(v) { numbered!(v, "resource:<resource>>=<n>[%]") }) do |c, v|
        ref, op, n = Kinds.split(v)
        rpg = c.engine.rpg
        have = rpg.resources? && c.actor ? YamiMUD.best_effort("condition: resource") { rpg.resource_value(c.actor, ref) } : nil
        if have && v.end_with?("%")
          max = YamiMUD.best_effort("condition: resource") { rpg.resource_max(c.actor, ref) }.to_f
          have = max.positive? ? have / max * 100.0 : 0
          next [Kinds.compare(have, op, n), "#{Kinds.words(ref)} #{OP_WORDS.fetch(op)}#{Kinds.fmt(n)}%"]
        end
        Kinds.measured(have, op, n, Kinds.words(ref))
      end

      kind("transformation", "transformation:<id>", "being in that form", check: ->(v) { ident!(v, "transformation") }) { |c, v| Kinds.gear(c, { "transformation" => v }) }
      kind("combat_state", "combat_state:<id>", "being stunned, burning, ...", check: ->(v) { ident!(v, "combat_state") }) { |c, v| Kinds.gear(c, { "combat_state" => v }) }
      kind("capability", "capability:<id>", "being able to swim, fly, dive, ...", check: ->(v) { ident!(v, "capability") }) { |c, v| Kinds.gear(c, { "capability" => v }) }
      kind("fighting", "fighting", "being in a fight") { |c, _| [c.actor && c.engine.combat.enabled? ? c.engine.combat.engaged?(c.actor) : false, "being in a fight"] }
      kind("flag", "flag:<flag>", "a flag on the character", quiet: true, check: ->(v) { ident!(v, "flag") }) { |c, v| c.actor.respond_to?(:flag?) && c.actor.flag?(v) }
      kind("role", "role:<role>", "a staff role, or a higher one", quiet: true,
           check: ->(v) { raise ValidationError, "roles are #{Permissions::ROLES.join(', ')}" unless Permissions::ROLES.include?(v) }) do |c, v|
        role = c.person? && c.world.role_of ? c.world.role_of.call(c.actor) : nil
        role ? Permissions.rank(role) >= Permissions.rank(v) : false
      end
      kind("player", "player", "a player, not an NPC", quiet: true) { |c, _| c.person? }

      # -- what one has ---------------------------------------------------------------------------------

      kind("item", "item:<prototype>[>=<n>]", "carrying it, or so many of it", check: ->(v) { ref!(split(v)[0], "item") }) do |c, v|
        ref, op, n = Kinds.split(v)
        have = Kinds.count_items(c, ref)
        name = Kinds.proto_name(c, ref)
        op ? [Kinds.compare(have, op, n), "#{OP_WORDS.fetch(op)}#{Kinds.fmt(n)} x #{name} (you have #{have})"] : [have.positive?, name]
      end

      WORN = lambda do |c, v|
        g = c.engine.gear
        on = g.enabled? && c.actor && Gear.holder?(c.actor) ? Array(g.state(c.actor).active) : []
        [on.any? { |i| i.proto_id == v }, "#{Kinds.proto_name(c, v)} worn or in hand"]
      end
      kind("equipped", "equipped:<prototype>", "wearing or wielding that item", check: ->(v) { ref!(v, "equipped") }, &WORN)
      kind("wielding", "wielding:<class or tag>", "a kind of weapon in hand, or equipment with that tag", check: ->(v) { ident!(v, "wielding") }) { |c, v| Kinds.gear(c, { "wielding" => v }) }
      kind("money", "money>=<n>", "money carried, in the usual currency", check: ->(v) { numbered!(v, "money>=<n>", ref: false) }) do |c, v|
        _, op, n = Kinds.split(v)
        cur = c.engine.economy.default_currency
        have = c.actor.respond_to?(:balance) ? c.actor.balance(cur) : 0
        [Kinds.compare(have, op, n), "#{OP_WORDS.fetch(op)}#{YamiMUD.best_effort('condition: money') { c.engine.economy.fmt(cur, n.to_i) } || "#{n.to_i} #{cur}"}"]
      end
      kind("pass", "pass:<id>", "a pass given by a trigger, until it runs out", check: ->(v) { ident!(v, "pass") }) do |c, v|
        [c.engine.triggers.pass?(c.actor, v), "permission (#{Kinds.words(v)})"]
      end

      # -- what one has done ----------------------------------------------------------------------------

      QUEST = ->(c, v) { (q = c.engine.gameplay&.quests) && [q, q.get(v)] }
      kind("quest", "quest:<quest>", "a quest completed", check: ->(v) { ident!(v, "quest") }) do |c, v|
        qs, q = QUEST.(c, v)
        done = c.person? && (q ? qs.completions(c.actor, q).positive? : c.actor.quest_log["completed"][v].to_i.positive?)
        [done, "#{q&.name || Kinds.words(v)} completed"]
      end
      kind("quest_active", "quest_active:<quest>", "a quest taken and not finished", check: ->(v) { ident!(v, "quest_active") }) do |c, v|
        qs, q = QUEST.(c, v)
        [c.person? && q ? qs.active?(c.actor, q) : false, "#{q&.name || Kinds.words(v)} under way"]
      end
      kind("quest_available", "quest_available:<quest>", "a quest that could be taken now", quiet: true, check: ->(v) { ident!(v, "quest_available") }) do |c, v|
        qs, q = QUEST.(c, v)
        c.person? && q ? qs.refusal(c.actor, q).nil? : false
      end
      kind("achievement", "achievement:<id>", "an achievement earned", check: ->(v) { ident!(v, "achievement") }) { |c, v| Kinds.gear(c, { "achievement" => v }) }
      kind("faction", "faction:<faction>>=<n>", "standing with a faction", check: ->(v) { numbered!(v, "faction:<faction>>=<n>") }) do |c, v|
        ref, op, n = Kinds.split(v)
        have = c.actor.respond_to?(:standing) ? c.actor.standing(ref) : 0
        [Kinds.compare(have, op, n), "standing #{OP_WORDS.fetch(op)}#{Kinds.fmt(n)} with #{Gear::Conditions.faction_name(c.engine, ref)} (yours is #{Kinds.fmt(have)})"]
      end
      kind("member", "member:<faction>[:<rank>]", "a member of a faction or organization, of that rank or higher", check: ->(v) { raise ValidationError, "member needs a faction" if v.empty? }) do |c, v|
        t = c.engine.territories
        fid, rank = v.split(":", 2)
        ok = c.person? && (t.member?(c.actor, "faction:#{fid}") || t.member?(c.actor, "org:#{fid}"))
        ok &&= t.at_least_rank?(c.actor, fid, rank) if rank
        [ok, "membership of #{Gear::Conditions.faction_name(c.engine, fid)}#{" (#{rank.tr('_', ' ')})" if rank}"]
      end

      # -- who is along ---------------------------------------------------------------------------------

      kind("companion", "companion[:<template>]", "a companion out with them, of any kind or that one", check: ->(v) { ident!(v, "companion") unless v.empty? }) do |c, v|
        cs = c.engine.companions
        list = cs.enabled? && c.person? ? cs.active_companions(c.actor) : []
        list = list.select { |x| x.companion_data["t"].to_s == v } unless v.empty?
        [!list.empty?, v.empty? ? "a companion with you" : "#{cs.defs.template(v)&.[]('name') || Kinds.words(v)} with you"]
      end
      kind("vehicle", "vehicle[:<prototype>]", "being in or on a vehicle or mount", check: ->(v) { ref!(v, "vehicle") unless v.empty? }) do |c, v|
        vs = c.engine.vehicles
        on = vs.enabled? && c.actor ? vs.vehicle_of(c.actor) : nil
        [!on.nil? && (v.empty? || on.proto_id == v), v.empty? ? "a mount or vehicle under you" : "#{Kinds.proto_name(c, v)} under you"]
      end
      kind("party", "party>=<n>", "so many people in the party", check: ->(v) { numbered!(v, "party>=<n>", ref: false) }) do |c, v|
        _, op, n = Kinds.split(v)
        ps = c.engine.parties
        p = ps.enabled? && c.actor ? ps.party_of(c.actor) : nil
        Kinds.measured(p ? p.members.size : 1, op, n, "a party of")
      end

      # -- where and when -------------------------------------------------------------------------------

      kind("time", "time:<from>-<to> or time:<phase>", "the hour (8-18) or part of the day (night)") do |c, v|
        [c.place && c.engine.environment ? c.engine.environment.time_matches?(c.place, v) : false, v.match?(/\A\d/) ? "the hours #{v}" : Kinds.words(v)]
      end
      kind("phase", "phase:<phase>", "a part of the day: dawn, day, dusk, night") do |c, v|
        [c.place && c.engine.environment ? c.engine.environment.clock_for(c.place).phase == v : false, Kinds.words(v)]
      end
      kind("season", "season:<season>", "the season") { |c, v| [c.place && c.engine.environment ? c.engine.environment.season(c.place).to_s == v : false, Kinds.words(v)] }
      kind("weather", "weather:<weather>", "the weather there") { |c, v| [c.place && c.engine.environment ? c.engine.environment.weather(c.place).to_s == v : false, "#{Kinds.words(v)} weather"] }
      kind("light", "light>=<n>", "how bright it is, 0 to 100", check: ->(v) { numbered!(v, "light>=<n>", ref: false) unless v.match?(/\A\d+\z/) }) do |c, v|
        _, op, n = Kinds.split(v.match?(/\A\d/) ? ">=#{v}" : v)
        [c.place && c.engine.environment ? Kinds.compare(c.engine.environment.light(c.place), op, n) : false, "#{op.start_with?('<') ? 'less' : 'more'} light"]
      end
      kind("terrain", "terrain:<terrain>", "the ground there") { |c, v| Kinds.gear(c, { "terrain" => v }) }
      kind("indoors", "indoors", "under a roof") { |c, _| Kinds.gear(c, { "indoors" => true }) }
      kind("environment", "environment:<type>", "the kind of environment: underwater, vacuum, ...") { |c, v| Kinds.gear(c, { "environment" => v }) }
      kind("state", "state:<name>", "a condition of the place, such as flooded", quiet: true) { |c, v| c.place && c.engine.environment ? c.engine.environment.condition?(c.place, v) : false }
      kind("rule", "rule:<rule>", "a rule of the zone", quiet: true) { |c, v| c.place ? (c.world.rules(c.place)[v] ? true : false) : false }
      kind("room", "room:<area:key>", "being in that room", quiet: true, check: ->(v) { ref!(v, "room") }) { |c, v| c.place&.id == v }
      kind("territory", "territory:<who>", "who one is in the territory there: controller, members, allies, neutral, hostile, permit, officers, claimed, unclaimed",
           check: ->(v) { raise ValidationError, "territory: one of #{TERRITORY.keys.join(', ')}" unless TERRITORY.key?(v) }) do |c, v|
        t = c.engine.territories
        held = t.enabled? && c.place ? t.at(c.place) : []
        ok = case v
             when "claimed" then held.any?(&:controller)
             when "unclaimed" then held.none?(&:controller)
             else c.person? && held.any? { |h| t.subject?(c.actor, h, v, "access") }
             end
        [ok, TERRITORY.fetch(v)]
      end
      TERRITORY = { "controller" => "authority from whoever controls this territory", "officers" => "being an officer of this territory",
                    "members" => "belonging to whoever controls this territory", "allies" => "being allied with whoever controls this territory",
                    "neutral" => "being neutral here", "hostile" => "being an enemy here", "permit" => "a permit for this territory",
                    "claimed" => "a territory someone controls", "unclaimed" => "a territory no one controls" }.freeze
      kind("controls", "controls:<territory>", "acting for whoever controls that territory", check: ->(v) { ident!(v, "controls") }) do |c, v|
        t = c.engine.territories
        h = t.enabled? ? t.holding(v) : nil
        [h && h.controller && c.person? ? t.acts_for?(c.actor, h.controller) || t.member?(c.actor, h.controller) : false, "authority over #{h&.name || Kinds.words(v)}"]
      end
      kind("mechanism", "mechanism:<prototype>=<state>", "a mechanism in the room is in that state", quiet: true,
           check: ->(v) { raise ValidationError, "write mechanism:<prototype>=<state>" unless v.match?(/\A[a-z0-9_:]+=[a-z0-9_]+\z/) }) do |c, v|
        ref, st = v.split("=", 2)
        Array(c.place&.items).any? { |i| i.proto_id == ref && c.engine.interactions&.state_of(i).to_s == st }
      end
      kind("here", "here:<prototype>", "an NPC or thing of that kind is in the room", quiet: true, check: ->(v) { ref!(v, "here") }) do |c, v|
        r = c.place
        r ? (r.items.any? { |i| i.proto_id == v } || r.actors.any? { |a| a.respond_to?(:proto_id) && a.proto_id == v }) : false
      end
      kind("timer", "timer:<id>", "a timer is running", quiet: true, check: ->(v) { ident!(v, "timer") }) { |c, v| c.engine.timers.running?(v, c.entity || c.place) }

      # -- in a conversation ----------------------------------------------------------------------------

      %w[affinity familiarity].each do |k|
        kind(k, "#{k}>=<n>", "#{k} of the NPC one talks to", quiet: true, check: ->(v) { numbered!(v, "#{k}>=<n>", ref: false) }) do |c, v|
          mind = c.npc && c.person? ? c.engine.brain&.mind(c.npc) : nil
          _, op, n = Kinds.split(v)
          mind ? Kinds.compare(mind.public_send(k, "c:#{c.actor.name.downcase}"), op, n) : false
        end
      end
      kind("memory", "memory:<kind>", "the NPC remembers that about them", quiet: true) do |c, v|
        mind = c.npc && c.person? ? c.engine.brain&.mind(c.npc) : nil
        mind ? !Array(mind.recall(v, subject: "c:#{c.actor.name.downcase}")).empty? : false
      end
      kind("seen", "seen:<node>", "they have been at that point of the conversation", quiet: true) do |c, v|
        c.person? && c.dialogue ? Array(c.engine.gameplay.dialogue.history(c.actor, c.dialogue)["seen"]).include?(v) : false
      end

      # -- others ---------------------------------------------------------------------------------------

      kind("condition", "condition:<name>", "another condition, by its name", check: ->(v) { ident!(v, "condition") }) { |c, v| c.engine.conditions.named(c, v) }
      kind("chance", "chance:<percent>", "so many times out of a hundred", quiet: true,
           check: ->(v) { raise ValidationError, "chance is 0 to 100" unless v.match?(/\A\d{1,3}(\.\d+)?\z/) && v.to_f <= 100 }) { |c, v| c.engine.conditions.roll < v.to_f }

      LIST.freeze
      BY_ID = LIST.to_h { |k| [k.id, k] }.freeze
    end
  end
end
