# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Branching dialogue (engine.gameplay.dialogue).
    #
    # A dialogue is a set of nodes; NPC prototypes name theirs in the
    # "dialogue" field. Defined by builders as a record (`recedit dialogue
    # <id>`, fields name, start, nodes) or by content packs:
    #
    #   dialogue :miller do
    #     start :hello
    #     nodes hello: { text: "Flour's dear this year.",
    #                    redirect: [{ if: ["quest:find_sacks"], to: "thanks" }],
    #                    choices: [{ text: "Need help?", to: "job", if: ["!quest_active:find_sacks"] },
    #                              { text: "Goodbye.", to: "end" }] },
    #           job: { text: "Find my sacks?", do: ["accept:find_sacks", "affinity:2"] },
    #           thanks: { text: "My sacks! Thank you.", do: ["remember:helped"] }
    #   end
    #
    # In content packs, conditions and effects may also be lambdas taking a
    # Dialogue::Turn (`if: ->(t) { t.player.flag?("x") }`).
    #
    # Node fields: text, redirect (first matching {if, to} jumps), do
    # (effects on entering), choices [{text, to, if, do, once}], next (auto
    # continue), end (finish after showing).
    #
    # Conditions (any may start with ! to negate):
    #   flag:<f>  quest:<id> (completed)  quest_active:<id>  quest_available:<id>
    #   faction:<id>>=<n>  affinity>=<n>  familiarity>=<n>  memory:<kind>
    #   seen:<node>  item:<proto>  money>=<n>  phase:<day phase>
    #   skill:<id>>=<n> (or skill:<id>)  knows:<technique>   (1.0.0, docs/SKILLS.md)
    # Effects:
    #   set_flag:<f>  clear_flag:<f>  give:<proto>  take:<proto>  pay:<n>  charge:<n>
    #   reputation:<faction>:<n>  affinity:<n>  accept:<quest>  complete:<quest>
    #   remember:<kind>  action:<world_action>  goto:<node>  end
    #
    # Each character keeps a history per dialogue (nodes seen, times
    # talked) in their player file; NPC minds remember conversations too.
    class Dialogue
      MAX_STEPS = 16
      CONDITION = /\A(?<neg>!)?(?<kind>flag|quest|quest_active|quest_available|faction|affinity|familiarity|memory|seen|item|money|phase|skill|knows):?(?<value>.*)\z/
      EFFECT = /\A(?<kind>set_flag|clear_flag|give|take|pay|charge|reputation|affinity|accept|complete|remember|action|goto|end)(?::(?<value>.*))?\z/

      # One step of a conversation, as hooks and conditions see it.
      Turn = Struct.new(:player, :npc, :dialogue, :node, :system, keyword_init: true) do
        def api = system.engine.api
        def mind = system.engine.brain&.mind(npc)
      end

      Conversation = Struct.new(:npc, :dialogue_id, :node, :choices, keyword_init: true)

      def initialize(system)
        @system = system
        @engine = system.engine
        @world = system.engine.world
      end

      # A dialogue definition as data: {"start", "nodes", "name"} (content
      # pack definitions take precedence over records of the same id).
      def get(id)
        return nil unless id

        if (d = @engine.content.get(:dialogue, id))
          nodes = (d[:nodes] || {}).to_h { |k, v| [k.to_s, deep_strings(v)] }
          return { "start" => (d[:start] || nodes.keys.first).to_s, "nodes" => nodes, "name" => d[:name] || id.to_s }
        end
        rec = @system.index.get("dialogue", id) or return nil
        rec.data.merge("start" => rec["start"] || rec["nodes"]&.keys&.first)
      end

      def deep_strings(v)
        case v
        when Hash then v.to_h { |k, x| [k.to_s, deep_strings(x)] }
        when Array then v.map { |x| deep_strings(x) }
        when Symbol then v.to_s
        else v
        end
      end

      def dialogue_for(npc)
        id = npc.is_a?(Mobile) && npc.proto_id && @world.prototype(npc.proto_id)&.[]("dialogue")
        id && get(id) ? id : nil
      end

      # -- validation (builder records) -----------------------------------------------------

      def self.check!(rec)
        nodes = rec["nodes"] || {}
        raise ValidationError, "nodes map node names to {text, choices, ...}" unless nodes.is_a?(Hash)
        raise ValidationError, "start #{rec['start']} is not a node" if rec["start"] && !nodes.key?(rec["start"])

        nodes.each do |name, n|
          raise ValidationError, "node #{name} must be an object" unless n.is_a?(Hash)

          bad = n.keys - %w[text redirect do choices next end]
          raise ValidationError, "node #{name} has no field #{bad.first}" unless bad.empty?

          Array(n["do"]).each { |e| check_effect!(e, nodes) }
          Array(n["redirect"]).each do |r|
            Array(r["if"]).each { |c| check_condition!(c) }
            raise ValidationError, "node #{name}: redirect to unknown node #{r['to']}" unless nodes.key?(r["to"].to_s)
          end
          raise ValidationError, "node #{name}: next is unknown node #{n['next']}" if n["next"] && !nodes.key?(n["next"])

          Array(n["choices"]).each do |c|
            raise ValidationError, "node #{name}: choices need text" unless c.is_a?(Hash) && c["text"]
            raise ValidationError, "node #{name}: choice goes to unknown node #{c['to']}" if c["to"] && c["to"] != "end" && !nodes.key?(c["to"])

            Array(c["if"]).each { |x| check_condition!(x) }
            Array(c["do"]).each { |e| check_effect!(e, nodes) }
          end
        end
        rec
      end

      def self.check_condition!(c)
        return if c.respond_to?(:call)

        m = Dialogue.own_condition(c)
        unless m
          begin
            return Conditions.check!(c)
          rescue ValidationError => e
            raise ValidationError, "condition '#{c}': #{e.message}"
          end
        end
        Rules.requirement("faction:#{m[:value]}") if m[:kind] == "faction"
        raise ValidationError, "condition '#{c}': write #{m[:kind]}>=<n>" if %w[affinity familiarity money].include?(m[:kind]) && !m[:value].match?(/\A(>=|<=|>|<|=)-?\d+\z/)
      end

      # One of the conversation's own plain kinds (with "!" before it to
      # negate); anything else is read as docs/CONDITIONS.md says.
      def self.own_condition(c)
        c.is_a?(Hash) || Conditions::Expression.compound?(c.to_s.delete_prefix("!")) ? nil : CONDITION.match(c.to_s)
      end

      def self.check_effect!(e, nodes)
        return if e.respond_to?(:call)

        m = EFFECT.match(e.to_s) or raise ValidationError, "effect '#{e}': kinds are set_flag, clear_flag, give, take, pay, charge, reputation, affinity, accept, complete, remember, action, goto, end"
        raise ValidationError, "effect '#{e}': goto an unknown node" if m[:kind] == "goto" && !nodes.key?(m[:value].to_s)
        raise ValidationError, "effect '#{e}': needs a value" if m[:value].to_s.empty? && m[:kind] != "end"
      end

      # -- running ---------------------------------------------------------------------------

      def start(player, npc)
        id = dialogue_for(npc) or return nil
        d = get(id)
        conv = Conversation.new(npc: npc, dialogue_id: id)
        hist = history(player, id)
        hist["n"] = hist["n"].to_i + 1
        hist["last"] = Time.now.utc.iso8601
        player.quests_changed!
        @engine.events.publish(:dialogue_started, actor: player, npc: npc, dialogue: id)
        @engine.events.publish(:talked, actor: player, npc: npc, room: player.room)
        enter(player, conv, d, d["start"])
      end

      # Picks choice number n (1-based). Returns [lines, conversation or nil].
      def choose(player, conv, n)
        d = get(conv.dialogue_id) or return [["The conversation trails off."], nil]
        choice = conv.choices[n - 1] or return [["(Choose 1-#{conv.choices.size}, or bye.)"], conv]
        turn = Turn.new(player: player, npc: conv.npc, dialogue: conv.dialogue_id, node: conv.node, system: @system)
        out = []
        begin
          run_effects(turn, choice["do"], out)
        rescue ValidationError => e
          return [[e.message], conv]
        end
        mark_once(player, conv, choice)
        target = out.delete(:end) ? "end" : (out.find { |x| x.is_a?(Array) && x[0] == :goto }&.last || choice["to"])
        out.reject! { |x| x.is_a?(Array) }
        return [out + ["#{conv.npc.name.sub(/\A./, &:upcase)} nods."], nil] if target.nil? || target == "end"

        lines, conv2 = enter(player, conv, d, target)
        [out + lines, conv2]
      end

      # Shows a node: follows redirects, runs its effects, lists choices.
      def enter(player, conv, d, name, depth = 0)
        node = d["nodes"][name] or return [["#{conv.npc.name} has nothing more to say."], nil]
        turn = Turn.new(player: player, npc: conv.npc, dialogue: conv.dialogue_id, node: name, system: @system)
        return [["#{conv.npc.name} loses the thread."], nil] if depth > MAX_STEPS

        if (r = Array(node["redirect"]).find { |x| all?(turn, x["if"]) })
          return enter(player, conv, d, r["to"], depth + 1)
        end

        seen = history(player, conv.dialogue_id)["seen"] ||= []
        seen << name unless seen.include?(name)
        seen.shift while seen.size > 100
        out = []
        out << "#{conv.npc.name.sub(/\A./, &:upcase)} says, '#{node['text']}'" if node["text"]
        begin
          run_effects(turn, node["do"], out)
        rescue ValidationError => e
          out << e.message
        end
        @engine.events.publish(:dialogue_node, actor: player, npc: conv.npc, dialogue: conv.dialogue_id, node: name)
        jump = out.find { |x| x.is_a?(Array) && x[0] == :goto }&.last
        ended = out.delete(:end)
        out.reject! { |x| x.is_a?(Array) }
        return [out, nil] if ended || node["end"]

        nxt = jump || node["next"]
        if nxt
          lines, c = enter(player, conv, d, nxt, depth + 1)
          return [out + lines, c]
        end
        choices = Array(node["choices"]).select { |c| all?(turn, c["if"]) && !once_done?(player, conv, name, c) }
        return [out, nil] if choices.empty?

        conv.node = name
        conv.choices = choices
        choices.each_with_index { |c, i| out << "  {cyan}#{i + 1}{x}. #{c['text']}" }
        out << "  (type a number, or bye)"
        [out, conv]
      end

      def history(player, id) = (player.conversations[id.to_s] ||= {})

      # -- conditions ---------------------------------------------------------------------------

      def all?(turn, conds) = Array(conds).all? { |c| met?(turn, c) }

      def met?(turn, cond)
        return cond.call(turn) ? true : false if cond.respond_to?(:call)

        m = Dialogue.own_condition(cond)
        unless m
          return @engine.conditions.met?(cond, actor: turn.player, npc: turn.npc, entity: turn.npc, room: turn.player.room, dialogue: turn.dialogue)
        end
        ok = check(turn, m[:kind], m[:value])
        m[:neg] ? !ok : ok
      end

      def check(turn, kind, value)
        p = turn.player
        q = @system.quests
        case kind
        when "flag" then p.flag?(value)
        when "quest" then (qq = q.get(value)) ? q.completions(p, qq).positive? : p.quest_log["completed"][value].to_i.positive?
        when "quest_active" then (qq = q.get(value)) ? q.active?(p, qq) : false
        when "quest_available" then (qq = q.get(value)) ? q.refusal(p, qq).nil? : false
        when "faction" then q.met?(p, Rules.requirement("faction:#{value}"))
        when "affinity", "familiarity"
          mind = turn.mind or return false
          id = "c:#{p.name.downcase}"
          compare(kind == "affinity" ? mind.affinity(id) : mind.familiarity(id), value)
        when "memory" then turn.mind&.recall(value, subject: "c:#{p.name.downcase}")&.any? || false
        when "seen" then Array(history(p, turn.dialogue)["seen"]).include?(value)
        when "item" then p.items.any? { |i| i.proto_id == value }
        when "money" then compare(p.balance(@system.default_currency), value)
        when "phase" then @engine.environment.clock_for(p.room).phase == value
        when "skill" # skill:<id>>=<n> (or just skill:<id>: has it at all; docs/SKILLS.md)
          sid, op = value.split(/(?=[<>=])/, 2)
          rpg = @engine.rpg
          v = rpg.enabled? && rpg.skills? ? rpg.skill_value(p, sid) : nil
          op ? !v.nil? && compare(v.floor, op) : !v.nil?
        when "knows" then @engine.rpg.enabled? && @engine.rpg.skills? && @engine.rpg.technique_known?(p, value) # (1.0.0)
        else false
        end
      end

      def compare(have, spec)
        m = spec.match(/\A(>=|<=|>|<|=)(-?\d+)\z/) or return false
        op = m[1]
        n = m[2].to_i
        { ">=" => have >= n, "<=" => have <= n, ">" => have > n, "<" => have < n, "=" => have == n }[op]
      end

      # -- effects -----------------------------------------------------------------------------------

      # Charges are checked before anything happens, so a choice the player
      # cannot afford changes nothing.
      def run_effects(turn, effects, out)
        list = Array(effects)
        list.each do |e|
          next if e.respond_to?(:call)

          m = EFFECT.match(e.to_s) or next
          if m[:kind] == "charge" && turn.player.balance(@system.default_currency) < m[:value].to_i
            raise ValidationError, "You can't afford that (#{m[:value]} #{@system.default_currency})."
          end
          if m[:kind] == "take" && turn.player.items.none? { |i| i.proto_id == m[:value] }
            raise ValidationError, "You don't have #{@world.prototype(m[:value])&.name || m[:value]}."
          end
        end
        list.each { |e| effect(turn, e, out) }
      end

      def effect(turn, e, out)
        if e.respond_to?(:call)
          r = e.call(turn)
          out << r if r.is_a?(String)
          return
        end
        m = EFFECT.match(e.to_s) or return
        p = turn.player
        v = m[:value].to_s
        cur = @system.default_currency
        case m[:kind]
        when "set_flag" then p.set_flag(v)
        when "clear_flag" then p.clear_flag(v)
        when "give"
          item = @world.spawn(v, into: p, spawned_by: "dialogue:#{turn.dialogue}")
          out << "#{turn.npc.name.sub(/\A./, &:upcase)} gives you #{item.name}."
        when "take"
          item = p.items.find { |i| i.proto_id == v }
          @world.transfer(item, turn.npc, actor: p, reason: :dialogue)
          out << "You hand over #{item.name}."
        when "pay"
          n = @engine.economy.issue(to: p, cur: cur, amount: v.to_i, source: "dialogue:#{turn.dialogue}")
          out << "You receive #{@engine.economy.fmt(cur, n)}."
        when "charge"
          @engine.economy.pay(from: p, to: turn.npc, cur: cur, amount: v.to_i, type: "payment", by: p, fee: false,
                              meta: { "dialogue" => turn.dialogue })
          out << "You pay #{@engine.economy.fmt(cur, v.to_i)}."
        when "reputation"
          f, n = v.split(":", 2)
          @system.factions.adjust(p, f, n.to_i, reason: :dialogue)
        when "affinity"
          turn.mind&.relate!("c:#{p.name.downcase}", affinity: v.to_i, familiarity: 1, now: Time.now.to_f)
        when "accept"
          quest = @system.quests.get(v) or return
          begin
            @system.quests.accept(p, quest, giver: turn.npc)
            out << "{green}Quest accepted: #{quest.name}.{x}"
          rescue ValidationError => err
            out << err.message
          end
        when "complete"
          quest = @system.quests.get(v) or return
          begin
            got = @system.quests.complete(p, quest, giver: turn.npc)
            out << "{green}Quest complete: #{quest.name}!{x}#{" You receive #{got.join(', ')}." unless got.empty?}"
          rescue ValidationError => err
            out << err.message
          end
        when "remember"
          turn.mind&.remember(v, "c:#{p.name.downcase}", now: Time.now.to_f, room: p.room&.id, salience: 5)
        when "action"
          defn = @engine.content.get(:world_action, v)
          Security::Guard.section("world_action #{v}") { defn.hook(:run).call(@engine.api, turn.npc, p) } if defn&.hook?(:run)
        when "goto" then out << [:goto, v]
        when "end" then out << :end
        end
      end

      def once_done?(player, conv, node, choice)
        choice["once"] && Array(history(player, conv.dialogue_id)["once"]).include?("#{node}/#{choice['text']}")
      end

      def mark_once(player, conv, choice)
        return unless choice["once"]

        (history(player, conv.dialogue_id)["once"] ||= []) << "#{conv.node}/#{choice['text']}"
      end
    end
  end
end
