# frozen_string_literal: true

module YamiMUD
  module AI
    # The state of one intelligent NPC, kept as plain JSON in
    # Mobile#mind_state (saved with its room as a soft change, so it
    # survives restarts without forcing commits):
    #
    #   needs   {"energy" => 0..100, ...}
    #   mem     [{"k" kind, "s" subject, "r" room, "t" time, "v" salience 1-10, "d" detail}]
    #   rel     {"c:<char>" | "n:<npc id>" => {"a" affinity -100..100, "f" familiarity 0..100, "t" time}}
    #   know    {"<kind>:<key>" => {"r" room, "t" time, "x" extra}}
    #   act     {"id", "dest", "phase" ("travel"|"busy"), "since", "until"}
    #   upd     last time needs were brought up to date (real seconds)
    #   talk    dialogue scratch (current node per character)
    class Mind
      # Bounds keep a large population's state (and garbage collector work)
      # in check: the least familiar relations and oldest facts go first.
      MAX_REL = 32
      MAX_KNOW = 48
      AFFINITY = 100

      attr_reader :npc, :spec, :state

      def initialize(npc, spec, needs_def, now)
        @npc = npc
        @spec = spec
        @needs_def = needs_def
        @state = npc.mind_state.is_a?(Hash) ? npc.mind_state : {}
        @state["needs"] ||= needs_def.transform_values { |d| d["start"].to_f }
        needs_def.each { |k, d| @state["needs"][k] ||= d["start"].to_f }
        @state["mem"] ||= []
        @state["rel"] ||= {}
        @state["know"] ||= {}
        @state["upd"] ||= now
        npc.mind_state = @state
        seed_knowledge(now)
      end

      def changed! = @npc.mind_changed!

      # -- needs -------------------------------------------------------------

      def need(name) = @state["needs"][name.to_s].to_f
      def needs = @state["needs"]

      # Brings needs up to date: `game_hours` have passed since the last call.
      def decay!(game_hours, now)
        return if game_hours <= 0

        @needs_def.each do |k, d|
          next if k == "energy" && sleeping?

          @state["needs"][k] = (need(k) - (d["decay"].to_f * game_hours)).clamp(0.0, 100.0).round(2)
        end
        @state["upd"] = now
        changed!
      end

      def satisfy!(name, amount)
        @state["needs"][name.to_s] = (need(name) + amount.to_f).clamp(0.0, 100.0).round(2)
        changed!
      end

      # -- traits and spec ------------------------------------------------------

      def trait(name) = (@traits ||= {})[name.to_s] ||= trait_value(name.to_s)
      def traits_reset! = (@traits = nil)

      def home = @spec["home"] || @npc.home_id
      def work = @spec["work"]
      def market = @spec["market"]
      def sleeping? = @state.dig("act", "id") == "sleep" && @state.dig("act", "phase") == "busy"
      def activity = @state.dig("act", "id")

      # -- memory ------------------------------------------------------------------

      def memory_size = (@spec["memory"] || 20).to_i

      # Remembers something. A repeated memory (same kind and subject) is
      # refreshed instead of duplicated. When full, the least salient,
      # oldest memory is forgotten.
      def remember(kind, subject, now:, room: nil, salience: 3, detail: nil)
        return if memory_size.zero?

        mem = @state["mem"]
        if (old = mem.find { |m| m["k"] == kind && m["s"] == subject })
          old["t"] = now.round(1)
          old["v"] = [old["v"].to_i, salience].max.clamp(1, 10)
          old["r"] = room if room
          old["d"] = detail if detail
        else
          mem << { "k" => kind, "s" => subject, "r" => room, "t" => now.round(1), "v" => salience.clamp(1, 10),
                   "d" => detail }.compact
          forget!(now) while mem.size > memory_size
        end
        changed!
      end

      def recall(kind = nil, subject: nil)
        @state["mem"].select { |m| (kind.nil? || m["k"] == kind) && (subject.nil? || m["s"] == subject) }
      end

      def forget!(now)
        mem = @state["mem"]
        victim = mem.min_by { |m| m["v"].to_f - ((now - m["t"].to_f) / 3600.0) }
        mem.delete(victim)
      end

      # -- relationships -------------------------------------------------------------

      def relation(id) = @state["rel"][id]
      def affinity(id) = relation(id)&.dig("a").to_i
      def familiarity(id) = relation(id)&.dig("f").to_i

      def relate!(id, affinity: 0, familiarity: 0, now: nil)
        rel = (@state["rel"][id] ||= { "a" => 0, "f" => 0 })
        rel["a"] = (rel["a"].to_i + affinity.to_i).clamp(-AFFINITY, AFFINITY)
        rel["f"] = (rel["f"].to_i + familiarity.to_i).clamp(0, 100)
        rel["t"] = now.round(1) if now
        if @state["rel"].size > MAX_REL
          drop = @state["rel"].reject { |k, _| k == id }.min_by { |_, r| [r["f"].to_i + r["a"].to_i.abs, r["t"].to_f] }
          @state["rel"].delete(drop.first) if drop
        end
        changed!
        rel
      end

      def friends = @state["rel"].select { |_, r| r["a"].to_i >= 20 }.keys

      # -- knowledge -----------------------------------------------------------------

      def know(key) = @state["know"][key]
      def knows?(key) = @state["know"].key?(key)

      def learn!(key, room: nil, now: nil, extra: nil)
        k = @state["know"]
        entry = (k[key] ||= {})
        entry["r"] = room if room
        entry["t"] = now.round(1) if now
        entry["x"] = extra unless extra.nil?
        if k.size > MAX_KNOW
          oldest = k.reject { |key2, _| key2 == key || key2.start_with?("place:home", "place:work") }.min_by { |_, e| e["t"].to_f }
          k.delete(oldest.first) if oldest
        end
        changed!
      end

      def forget_fact!(key)
        changed! if @state["know"].delete(key)
      end

      def known(prefix) = @state["know"].select { |k, _| k.start_with?(prefix) }

      # -- activity -----------------------------------------------------------------------

      def act = @state["act"]

      def set_act!(h)
        @state["act"] = h.compact
        changed!
      end

      def clear_act! = set_act!({})

      private

      def trait_value(name)
        own = @spec.dig("traits", name)
        return own.to_f if own

        base = Brain.personality_traits(@spec["personality"])
        (base[name] || 0.5).to_f
      end

      def seed_knowledge(now)
        { "place:home" => home, "place:work" => work, "place:market" => market }.each do |k, r|
          next if r.nil? || knows?(k)

          @state["know"][k] = { "r" => r, "t" => now.round(1) }
        end
      end
    end
  end
end
