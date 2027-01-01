# frozen_string_literal: true

module YamiMUD
  module WebUI
    # The parts of a web client's state no other GMCP package carries: the
    # game's look and words, commands, quests, effects outside combat, what
    # techniques cost and a machine's own statistics.
    class StateView
      # A command's words for contextual controls: [label, command]. "{}"
      # is replaced by the client with the name it is about; a control
      # ending in "…" puts its command in the input line to be completed.
      COMPANION = [["Follow", "companion follow {}"], ["Stay", "companion stay {}"], ["Defend me", "companion defend {}"],
                   ["Attack my target", "companion attack {}"], ["Summon", "companion summon {}", "inactive"],
                   ["Dismiss", "companion dismiss {}"], ["Status", "companion status {}"], ["Feed…", "companion feed {} "],
                   ["Behavior…", "companion behavior {} "]].freeze
      PARTY = [["Invite…", "party invite "], ["Ready check", "party ready"], ["Follow leader", "party follow"], ["Assist", "party assist {}", "member"],
               ["Leave", "party leave"], ["Accept", "party accept {}", "invite"], ["Decline", "party decline {}", "invite"],
               ["Create a party", "party create", "alone"]].freeze
      VEHICLE = [["Start", "start"], ["Power down", "powerdown"], ["Accelerate", "accelerate"], ["Brake", "brake"], ["Take off", "takeoff"],
                 ["Land", "land"], ["Sensors", "sensors"], ["Diagnostics", "diagnostics"], ["Components", "components"], ["Crew", "crew"],
                 ["Refuel", "refuel"], ["Take the controls", "pilot"], ["Get out", "dismount"], ["Eject", "eject"]].freeze
      # (more for a vessel with a hull of its own: Environs)
      VESSEL = [["Dive", "dive"], ["Surface", "surface"], ["Anchor", "anchor"], ["Life support", "lifesupport"], ["Close bulkheads", "bulkheads close"],
                ["Open bulkheads", "bulkheads open"], ["Drive", "jump"]].freeze
      MOUNT = [["Dismount", "dismount"], ["Ride", "pilot"], ["Fight as rider", "mounted rider"], ["Let it fight", "mounted mount"]].freeze
      COMBAT = [["Flee", "flee"], ["Disengage", "disengage"], ["Clear queue", "queue clear"], ["Cancel action", "cancel action"]].freeze

      def initialize(engine)
        @engine = engine
      end

      # -- the game's look and words ----------------------------------------------------------------

      def game_key = title.downcase.gsub(/[^a-z0-9]+/, "-").delete_prefix("-").delete_suffix("-")[0, 40]

      def client_defs = @engine.content.all(:web_client)

      # The configuration's word, else the last pack's that says one.
      def setting(key)
        v = @engine.config["webclient.#{key}"]
        return v unless v.nil? || v == ""

        client_defs.reverse_each { |d| (x = d[key.to_sym]) && (return x) }
        nil
      end

      def title = (setting("title") || @engine.config["server.name"]).to_s

      # The engine's own logo and colours stand in while a game goes by the
      # engine's name: the whole logo for "YamiMUD", the gem beside a longer
      # name ("YamiMUD II"). A game with its own name or emblem has neither.
      def logo
        return nil if setting("emblem")

        Presentation::Brand.logo(title)
      end

      def welcome
        packs = client_defs
        themes = @engine.content.all(:web_theme).first(24)
        default = @engine.config["webclient.theme"] || themes.reverse.find { |d| d[:default] }&.id || (logo && "yamimud")
        { "v" => 1, "time" => Time.now.to_i, "game" => title, "key" => game_key, "tagline" => setting("tagline"), "emblem" => setting("emblem"), "logo" => logo, "welcome" => setting("welcome"),
          "engine" => VERSION, "terms" => packs.map { |d| d[:terms] || {} }.reduce({}, :merge).merge(plain(@engine.config["webclient.terms"])),
          "tabs" => tabs(packs), "themes" => themes.map { |d| theme(d) }, "theme" => default&.to_s,
          "login" => { "new" => @engine.config["security.allow_new_accounts"] ? true : false }, "refresh" => @engine.config["webclient.refresh"] }.compact
      end

      def plain(h) = h.is_a?(Hash) ? h.to_h { |k, v| [k.to_s, v.to_s[0, 32]] } : {}

      def theme(d)
        { "id" => d.id.to_s, "name" => d[:name], "description" => d[:description], "base" => d[:base], "colors" => d[:colors], "combat" => d[:combat], "text" => d[:text],
          "rarity" => d[:rarity], "resources" => d[:resources], "font" => d[:font], "title_font" => d[:title_font], "text_font" => d[:text_font] }.compact
      end

      # The communication tab of each channel: a pack's word, else by what
      # the channel is for (staff channels are system messages).
      def tabs(packs)
        said = packs.map { |d| d[:channels] || {} }.reduce({}, :merge)
        out = { "say" => "roleplay", "emote" => "roleplay", "tell" => "tells", "party" => "party" }
        @engine.channels.all.each do |c|
          out[c.name] = case c.name
                        when /faction|guild|clan|war/ then "faction"
                        when /trade|market|auction/ then "trade"
                        when /party|group/ then "party"
                        else c.capability.to_s == "play" ? "general" : "system"
                        end
        end
        out.merge(said)
      end

      # -- commands ---------------------------------------------------------------------------------

      # The commands this account may use, for completion and suggestions.
      def commands(session)
        role = session.account&.role || "player"
        { "commands" => @engine.commands.available_to(role).map do |c|
          [c.name, c.aliases.first(4), c.category.to_s, c.usage.to_s.lines.first.to_s.strip[0, 160]]
        end }
      end

      def controls(session)
        role = session.account&.role || "player"
        ok = ->(line) { @engine.commands.lookup_exact(line[/\A\S+/], role) ? true : false }
        { "companion" => COMPANION, "party" => PARTY, "vehicle" => VEHICLE, "vessel" => VESSEL, "mount" => MOUNT, "combat" => COMBAT }
          .transform_values { |list| list.select { |_, line| ok.(line) } }
          .merge("detail" => ok.("combat x") ? %w[compact standard detailed] : [])
      end

      # -- quests -----------------------------------------------------------------------------------

      def quests(char)
        q = @engine.gameplay&.quests or return nil
        active = q.active(char).map do |quest|
          { "id" => quest.key, "name" => ANSI.strip(quest.name.to_s), "summary" => ANSI.strip((quest["summary"] || quest["description"]).to_s)[0, 600],
            "objectives" => q.status(char, quest).map do |s|
              { "text" => ANSI.strip(q.describe(s.objective).to_s), "done" => s.done ? true : false, "have" => s.have,
                "need" => s.have ? s.objective.count : nil }.compact
            end }
        end
        done = char.quest_log["completed"].select { |_, n| n.to_i.positive? }.filter_map { |k, n| (d = q.get(k)) && { "name" => ANSI.strip(d.name.to_s), "times" => n.to_i } }
        { "active" => active, "completed" => done.last(200) }
      end

      # -- effects, techniques, vehicles ------------------------------------------------------------

      # What is on the character, in a fight or not. The time left is sent
      # as the moment it ends (seconds from now would differ every time).
      def effects(char)
        c = @engine.combat
        return nil unless c.enabled?

        t = Time.now.to_f
        { "effects" => c.active_effects(char).first(40).map do |e|
          left = e["left"]
          e.reject { |k, _| k == "left" }.merge(left ? { "until" => (t + left).round } : {})
        end }
      end

      # What each technique costs and why one can't be used, by its name
      # (Char.Techniques lists them).
      def techniques(char)
        s = @engine.shortcuts
        return nil unless s.enabled?

        cb = @engine.combat.combatant_of(char)
        learned = @engine.rpg.enabled? ? @engine.rpg.technique_actions : {}
        list = s.candidates(char).first(400).to_h do |d|
          costs = (d["costs"] || {}).to_h { |r, n| [r.to_s, n.to_f.round(1)] }
          why = s.usable?(char, d)
          why ||= "you are not in a state to do that" if @engine.combat.restricting_state(cb, d)
          [d.name, { "kind" => d["kind"].to_s, "costs" => costs.empty? ? nil : costs, "cooldown" => d["cooldown"].to_f.positive? ? d["cooldown"].to_f.round(1) : nil,
                     "learned" => (true if learned.key?(d.id)), "why" => why.is_a?(String) ? why[0, 120] : nil }.compact]
        end
        { "techniques" => list }
      end

      # A machine's or a mount's own statistics, for whoever is aboard it.
      # Never mixed with the character's (Char.Stats).
      def vehicle(char)
        vs = @engine.vehicles
        return nil unless vs.enabled?

        v = vs.vehicle_of(char) or return { "id" => nil }
        rpg = @engine.rpg
        stats = rpg.enabled? ? Array(rpg.sheet(v)).first(24).map { |r| { "name" => r["name"], "abbrev" => r["abbrev"], "value" => r["effective"], "rank" => r["effective_rank"] }.compact } : []
        res = rpg.enabled? && rpg.resources? ? Array(rpg.resource_sheet(v)) : []
        { "id" => v.id, "mount" => vs.biological?(v), "stats" => stats,
          "resources" => res.map { |r| { "id" => r["id"], "name" => r["name"], "color" => r["color"], "value" => r["value"].to_f.round(1), "max" => r["max"].to_f.round(1) } } }
      end
    end
  end
end
