# frozen_string_literal: true

module YamiMUD
  module Studio
    # Plays a dialogue against a pretend player state, touching nothing.
    #
    #   state: {"flags": [], "quests_done": [], "quests_active": [], "quests_available": [],
    #           "money": 0, "affinity": 0, "familiarity": 0, "items": [], "seen": [],
    #           "factions": {"guild": 50}, "memories": [], "phase": "day"}
    #
    # `path` is a list of choice numbers taken from the start (or `node`).
    # Effects update the pretend state as they would update a player, so a
    # multi-step preview follows flags, money and quests along the way.
    # Lambda conditions and effects (content packs) cannot be previewed and
    # are reported as such.
    class Preview
      def initialize(engine, dialogue, state)
        @engine = engine
        @d = dialogue
        @s = {
          "flags" => Array(state["flags"]).map(&:to_s), "quests_done" => Array(state["quests_done"]).map(&:to_s),
          "quests_active" => Array(state["quests_active"]).map(&:to_s),
          "quests_available" => Array(state["quests_available"]).map(&:to_s),
          "money" => state["money"].to_i, "affinity" => state["affinity"].to_i, "familiarity" => state["familiarity"].to_i,
          "items" => Array(state["items"]).map(&:to_s), "seen" => Array(state["seen"]).map(&:to_s),
          "factions" => (state["factions"] || {}).to_h { |k, v| [k.to_s, v.to_i] },
          "memories" => Array(state["memories"]).map(&:to_s), "phase" => (state["phase"] || "day").to_s
        }
        @log = []
      end

      def run(node, path)
        name = (node || @d["start"] || @d["nodes"]&.keys&.first).to_s
        transcript = []
        view = enter(name, transcript)
        path.first(50).each do |n|
          break unless view && view["choices"]

          choice = view["choices"].select { |c| c["available"] }[n - 1] or break
          transcript << "> #{choice['text']}"
          ok = effects(choice["do"], transcript)
          break unless ok

          to = @jump || choice["to"] || "end"
          @jump = nil
          if to == "end"
            view = nil
            transcript << "(the conversation ends)"
            break
          end
          view = enter(to, transcript)
        end
        { "transcript" => transcript, "at" => view && view["node"], "choices" => view && view["choices"], "state" => @s }
      end

      private

      def enter(name, transcript, depth = 0)
        node = @d.dig("nodes", name)
        unless node
          transcript << "(unknown node #{name})"
          return nil
        end
        return nil if depth > 16

        if (r = Array(node["redirect"]).find { |x| all?(x["if"]) })
          transcript << "(redirect: #{Array(r['if']).join(', ')} → #{r['to']})"
          return enter(r["to"], transcript, depth + 1)
        end
        @s["seen"] |= [name]
        transcript << "NPC: #{node['text']}" if node["text"]
        effects(node["do"], transcript)
        if @jump || node["next"]
          to = @jump || node["next"]
          @jump = nil
          return enter(to, transcript, depth + 1)
        end
        if node["end"]
          transcript << "(the conversation ends)"
          return nil
        end
        choices = Array(node["choices"]).map do |c|
          failing = Array(c["if"]).reject { |cond| met?(cond) }
          { "text" => c["text"], "to" => c["to"], "available" => failing.empty?, "hidden_because" => failing.map(&:to_s), "do" => c["do"] }
        end
        { "node" => name, "choices" => choices }
      end

      def all?(conds) = Array(conds).all? { |c| met?(c) }

      def met?(cond)
        return true if !cond.is_a?(String) # a lambda: cannot be previewed; assumed true

        plain = cond.delete_prefix("!")
        return combined?(cond) if Conditions::Expression.compound?(plain)

        neg = cond.start_with?("!")
        kind, value = plain.split(":", 2)
        if value.nil? && (m = cond.delete_prefix("!").match(/\A(affinity|familiarity|money)(.+)\z/))
          kind, value = m[1], m[2]
        end
        ok = case kind
             when "flag" then @s["flags"].include?(value)
             when "quest" then @s["quests_done"].include?(value)
             when "quest_active" then @s["quests_active"].include?(value)
             when "quest_available" then @s["quests_available"].include?(value)
             when "faction"
               f, op, n = value.to_s.match(/\A([a-z][a-z0-9_]*)\s*(>=|<=|>|<|=)\s*(-?\d+)\z/)&.captures
               f ? compare(@s["factions"][f].to_i, op, n.to_i) : false
             when "affinity", "familiarity", "money"
               op, n = value.to_s.match(/\A(>=|<=|>|<|=)(-?\d+)\z/)&.captures
               op ? compare(@s[kind].to_i, op, n.to_i) : false
             when "memory" then @s["memories"].include?(value)
             when "seen" then @s["seen"].include?(value)
             when "item" then @s["items"].include?(value)
             when "phase" then @s["phase"] == value
             else false
             end
        neg ? !ok : ok
      end

      # "flag:a and not item:b:c" (docs/CONDITIONS.md): each part as above.
      def combined?(text)
        holds?(Conditions::Expression.parse(text))
      rescue ValidationError
        false
      end

      def holds?(tree)
        case tree[0]
        when "and" then tree[1].all? { |t| holds?(t) }
        when "or" then tree[1].any? { |t| holds?(t) }
        when "not" then !holds?(tree[1])
        when "is" then met?(Conditions::Expression.term(tree))
        else true # (equipment's kind of condition: cannot be previewed; assumed true)
        end
      end

      def compare(a, op, b) = { ">=" => a >= b, "<=" => a <= b, ">" => a > b, "<" => a < b, "=" => a == b }[op]

      # Returns false if a charge or take would fail (nothing happens then).
      def effects(list, transcript)
        list = Array(list)
        list.grep(String).each do |e|
          kind, v = e.split(":", 2)
          if kind == "charge" && @s["money"] < v.to_i
            transcript << "(cannot afford #{v}: the choice does nothing)"
            return false
          end
          if kind == "take" && !@s["items"].include?(v)
            transcript << "(does not have #{v}: the choice does nothing)"
            return false
          end
        end
        list.each do |e|
          unless e.is_a?(String)
            transcript << "(content-pack code: not previewed)"
            next
          end
          kind, v = e.split(":", 2)
          case kind
          when "set_flag" then @s["flags"] |= [v]
          when "clear_flag" then @s["flags"] -= [v]
          when "give" then @s["items"] << v
          when "take" then @s["items"].delete_at(@s["items"].index(v))
          when "pay" then @s["money"] += v.to_i
          when "charge" then @s["money"] -= v.to_i
          when "reputation"
            f, n = v.split(":", 2)
            @s["factions"][f] = (@s["factions"][f].to_i + n.to_i).clamp(-1000, 1000)
          when "affinity" then @s["affinity"] = (@s["affinity"] + v.to_i).clamp(-100, 100)
          when "accept" then @s["quests_active"] |= [v]
          when "complete"
            @s["quests_active"] -= [v]
            @s["quests_done"] |= [v]
          when "remember" then @s["memories"] |= [v]
          when "goto" then @jump = v
          end
          transcript << "(#{e})"
        end
        true
      end
    end
  end
end
