# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Working deposits: timed, repeatable projects (mixed into
    # Extraction::System). Docs: docs/EXTRACTION.md#extraction.
    #
    # A project is one character at one activity on one deposit (or, for
    # surveying and prospecting, in one room), for one or more cycles. A
    # cycle checks everything (access, tools, requirements, costs, the
    # extractor limit), spends its costs (rpg resources, consumables, a
    # per-cycle fee), waits its time, then checks again and settles:
    #
    #   chance   success (skill against difficulty, tool power, environment)
    #   amount   units (the resource's yield, efficiency, skill, criticals)
    #   quality  a tier (the deposit's distribution, shifted by skill, tool,
    #            degradation and effects), purity, contamination
    #
    # Units come out of the deposit only as they are delivered: the
    # deposit's quantity and the items made from it change in the same
    # tick and are written in the same snapshot. Nothing is delivered for a
    # cycle that doesn't finish (moving away, a fight, logging out, `stop`),
    # so disconnecting can't duplicate anything. A deposit never goes below
    # zero, and the extractor limit counts projects and running machines.
    module Extracting
      Project = Struct.new(:id, :char, :act, :dep, :cycle, :cycles, :started, :ends, :room, :task, :tool, :res, keyword_init: true)

      def project_of(c) = @projects[c.respond_to?(:id) ? c.id : c.to_s]
      def busy?(c) = !project_of(c).nil?

      # Extractors working a deposit now: projects and running machines.
      def extractors_on(dep)
        @projects.values.count { |p| p.dep == dep.id } + running_machines_on(dep)
      end

      # -- activities and targets -----------------------------------------------------------------

      def activity!(word)
        act = word.is_a?(Gear::Def) ? word : (@defs.activity(word) || @defs.find(:activity, word))
        raise ValidationError, "There is no such activity." unless act

        act
      end

      # Activities a command word stands for.
      def activities_for_command(word)
        w = word.to_s.downcase
        @defs.all(:activity).values.select { |a| a["command"].to_s == w || Array(a["aliases"]).include?(w) }
      end

      def resource_eligible?(act, res)
        return false unless res

        list = Array(act["resources"])
        cats = Array(act["categories"])
        return true if list.empty? && cats.empty?

        list.include?(res.id) || cats.include?(res["category"].to_s)
      end

      # The resources of a deposit an activity can take (with their weights).
      def eligible_resources(act, dep)
        (dep["resources"] || {}).filter_map do |rid, w|
          r = @defs.resource(rid)
          [r, w.to_f] if r && w.to_f.positive? && resource_eligible?(act, r)
        end
      end

      def deposit_eligible?(act, dep)
        case act["mode"]
        when "restore" then dep["restorable"] == true || regen_model(dep) == "assisted"
        else !eligible_resources(act, dep).empty?
        end
      end

      # The deposit a command means: by name, type, resource, or the only one.
      def pick_deposit(c, act, words)
        list = visible_deposits(c).select { |d| deposit_eligible?(act, d) }
        w = words.to_s.strip.downcase
        if w.empty?
          raise ValidationError, "There is nothing here to #{verb(act)}." if list.empty?
          raise ValidationError, "Which? #{list.map(&:name).join(', ')}." if list.size > 1

          return list.first
        end
        n = w[/\A(\d+)\./, 1]&.to_i
        w = w.sub(/\A\d+\./, "")
        hits = list.select do |d|
          names = [d.name, d.id, d["type"].to_s, *(d["resources"] || {}).keys.map { |r| @defs.resource(r)&.name.to_s }]
          names.any? { |x| x.to_s.downcase == w || x.to_s.downcase.split(/[\s_]+/).any? { |p| p.start_with?(w) } }
        end
        raise ValidationError, "There is no #{w} here to #{verb(act)}." if hits.empty?

        hits[(n || 1) - 1] || hits.first
      end

      def verb(act) = (act["verb"] || act["command"] || act.name.to_s.downcase).to_s

      # -- tools ------------------------------------------------------------------------------

      # A tool's description: {"tags", "rank", "extraction" => {...}} or nil.
      def tool_info(item)
        g = @engine.gear
        if g.enabled? && g.gear?(item)
          v = g.view(item)
          return nil unless v.tool && v.functional

          { "tags" => Array(v.tool["tags"]).map(&:to_s), "rank" => v.quality_rank.to_f + v.tool["bonus"].to_f,
            "extraction" => v.tool["extraction"] || {}, "wear" => v.tool["wear"] }
        else
          t = item.proto_id && world.prototype(item.proto_id)&.data&.dig("gear", "tool")
          t.is_a?(Hash) ? { "tags" => Array(t["tags"]).map(&:to_s), "rank" => t["bonus"].to_f, "extraction" => t["extraction"] || {}, "wear" => t["wear"] } : nil
        end
      end

      # [[item, info, holder], ...] of tools within reach: carried, then a
      # mount's or vehicle's (when the activity allows them).
      def tools_carried(c, act = nil)
        out = []
        Array(c.respond_to?(:items) ? c.items : []).each do |i|
          info = tool_info(i)
          out << [i, info, c] if info
        end
        v = act && (act["mounted"] || act["vehicle"]) && vehicle_of(c)
        if v
          bio = YamiMUD.best_effort("extraction: mount") { @engine.vehicles.biological?(v) }
          if (bio && act["mounted"]) || (!bio && act["vehicle"] && YamiMUD.best_effort("extraction: operational") { @engine.vehicles.operational?(v) })
            v.items.each do |i|
              info = tool_info(i)
              out << [i, info, v] if info
            end
          end
        end
        out
      end

      def vehicle_of(c)
        vs = @engine.vehicles
        vs.enabled? && vs.respond_to?(:vehicle_of) ? vs.vehicle_of(c) : nil
      end

      # The best tool for an activity and resource: [item, info, holder] or nil.
      def tool_for(c, act, res = nil)
        tags = Array(act["tools"]) + Array(res&.[]("tools"))
        return nil if tags.empty?

        cands = tools_carried(c, act).select do |item, info, holder|
          next false unless (info["tags"] & Array(act["tools"])).any? || Array(act["tools"]).empty?
          next false unless (Array(res&.[]("tools")) - info["tags"]).empty?
          next false if act["held"] && holder.equal?(c) && !Gear::ItemData.worn?(item)

          x = info["extraction"] || {}
          next false if x["activities"] && !Array(x["activities"]).include?(act.id)
          next false if res && x["resources"] && !Array(x["resources"]).include?(res.id)
          next false if res && x["categories"] && !Array(x["categories"]).include?(res["category"].to_s)

          x["requires"].nil? || Gear::Conditions.met?(@engine, c, x["requires"])
        end
        cands.max_by { |_, info, _| [info["extraction"]["power"].to_f, info["rank"]] }
      end

      def tool_needed?(act, res = nil) = !(Array(act["tools"]) + Array(res&.[]("tools"))).empty?

      # -- requirements and environment ---------------------------------------------------------------

      def stat_value(entity, stat)
        rpg = @engine.rpg
        return 0.0 unless stat && rpg.enabled? && rpg.defs.find(stat)

        YamiMUD.best_effort("extraction: stat") { rpg.value(entity, rpg.defs.find(stat).id) }.to_f
      end

      # [ok, why, multiplier] of a place's surroundings against an
      # environment spec.
      def environment_check(room, spec)
        return [true, nil, 1.0] if spec.nil? || spec.empty?

        env = @engine.environment
        season = env && YamiMUD.best_effort("extraction: season") { env.season(room) }
        weather = env && YamiMUD.best_effort("extraction: weather") { env.weather(room) }
        conds = (env && YamiMUD.best_effort("extraction: conditions") { env.conditions(room) }) || {}
        if spec["seasons"] && !Array(spec["seasons"]).include?(season.to_s)
          return [false, "Not in this season.", 0.0]
        end
        return [false, "Not in this weather.", 0.0] if spec["weather"] && !Array(spec["weather"]).include?(weather.to_s)
        if spec["time"] && env && !YamiMUD.best_effort("extraction: time") { env.time_matches?(room, spec["time"].to_s) }
          return [false, "Not at this hour.", 0.0]
        end
        if spec["terrain"] && !Array(spec["terrain"]).include?(world.env(room)["terrain"].to_s)
          return [false, "Not on this ground.", 0.0]
        end
        return [false, "Not here.", 0.0] if spec.key?("indoors") && (world.env(room)["indoors"] ? true : false) != spec["indoors"]
        missing = Array(spec["conditions"]).reject { |n| conds.key?(n.to_s) }
        return [false, "Not as things are here.", 0.0] unless missing.empty?
        return [false, "Not as things are here.", 0.0] if Array(spec["without"]).any? { |n| conds.key?(n.to_s) }

        f = 1.0
        mods = spec["modifiers"] || {}
        f *= (mods.dig("seasons", season.to_s) || 1).to_f if mods["seasons"]
        f *= (mods.dig("weather", weather.to_s) || 1).to_f if mods["weather"]
        (mods["conditions"] || {}).each { |n, m| f *= m.to_f if conds.key?(n.to_s) }
        [true, nil, f]
      end

      # Everything a cycle needs, checked (raises ValidationError): returns
      # {resources: [[res, weight]], tool: [item, info, holder], env: factor}.
      def plan!(c, act, dep, costs: true)
        room = c.room
        why = world_refusal(room)
        raise ValidationError, why if why

        plan = { env: 1.0, resources: [], tool: nil }
        if dep
          check_access!(c, dep)
          limit = dep["extractors"].to_i
          mine = project_of(c)&.dep == dep.id ? 1 : 0
          if limit.positive? && extractors_on(dep) - mine >= limit
            raise ValidationError, "#{dep.name.sub(/\A./, &:upcase)} has as many people working it as it can take."
          end
          ok, why, f = environment_check(room, dep["environment"])
          raise ValidationError, why unless ok

          plan[:env] *= f
          if act["mode"] == "extract"
            settle(dep)
            raise ValidationError, "#{dep.name.sub(/\A./, &:upcase)} has nothing left to take." if dep.remaining < 1

            last_why = "You can't #{verb(act)} #{dep.name}."
            eligible_resources(act, dep).each do |res, w|
              ok, why = Gear::Conditions.check(@engine, c, res["requires"])
              (last_why = "You can't #{verb(act)} #{res.name.downcase}: #{why}." and next) unless ok
              eok, ewhy, ef = environment_check(room, res["environment"])
              (last_why = ewhy and next) unless eok
              tool = tool_for(c, act, res)
              (last_why = "You need #{tool_words(act, res)} to #{verb(act)} #{res.name.downcase}." and next) if tool_needed?(act, res) && !tool
              plan[:resources] << [res, w, ef, tool]
            end
            raise ValidationError, last_why if plan[:resources].empty?
          end
        end
        if %w[survey prospect restore].include?(act["mode"]) && tool_needed?(act)
          plan[:tool] = tool_for(c, act) or raise ValidationError, "You need #{tool_words(act)} to #{verb(act)}."
        end
        ok, why = Gear::Conditions.check(@engine, c, act["requires"])
        raise ValidationError, "You can't #{verb(act)}: #{why}." unless ok

        if costs # (not again when a paid cycle ends)
          choose!(plan)
          check_costs!(c, act, plan)
        end
        # (territorial claims, war, property: any system may still refuse)
        ev = publish(:before_extract, character: c, deposit: dep&.id, activity: act.id, room: room.id)
        raise ValidationError, (ev.cancel_reason || "You can't do that now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        plan
      end

      def tool_words(act, res = nil)
        tags = (Array(act["tools"]) + Array(res&.[]("tools"))).uniq
        tags.map { |t| "#{t.match?(/\A[aeiou]/) ? 'an' : 'a'} #{t.tr('_', ' ')}" }.join(" or ")
      end

      def check_costs!(c, act, plan)
        rpg = @engine.rpg
        (act["costs"] || {}).each do |res, n|
          next unless rpg.enabled?

          have = YamiMUD.best_effort("extraction: cost") { rpg.resource_value(c, res) }
          next if have.nil? # (a resource this character doesn't have costs nothing)
          raise ValidationError, "You are too tired to #{verb(act)} (#{res} #{n.to_f.round(1)})." if have < n.to_f
        end
        tool = plan_tool(plan)
        if tool && (costs = tool[1]["extraction"]["costs"]) && rpg.enabled?
          costs.each do |res, n|
            have = YamiMUD.best_effort("extraction: tool cost") { rpg.resource_value(tool[2], res) }
            next if have.nil?
            raise ValidationError, "#{tool[2].name.sub(/\A./, &:upcase)} lacks #{res} to run #{tool[0].name}." if have < n.to_f
          end
        end
        (act["consumes"] || {}).each do |ref, n|
          have = c.items.select { |i| i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }
          name = world.prototype(ref)&.name || ref
          raise ValidationError, "You need #{n.to_i == 1 ? name : "#{n.to_i} x #{name}"} to #{verb(act)}." if have < n.to_i
        end
      end

      # Spends a cycle's costs (after plan!, so they are there).
      def spend_costs!(c, act, plan)
        rpg = @engine.rpg
        if rpg.enabled?
          (act["costs"] || {}).each do |res, n|
            next if YamiMUD.best_effort("extraction: cost") { rpg.resource_value(c, res) }.nil?

            rpg.consume(c, res, n.to_f, reason: :extraction)
          end
          tool = plan_tool(plan)
          if tool && (costs = tool[1]["extraction"]["costs"])
            costs.each do |res, n|
              next if YamiMUD.best_effort("extraction: tool cost") { rpg.resource_value(tool[2], res) }.nil?

              rpg.consume(tool[2], res, n.to_f, reason: :extraction)
            end
          end
        end
        (act["consumes"] || {}).each do |ref, n|
          left = n.to_i
          c.items.select { |i| i.proto_id == ref }.each do |i|
            break if left <= 0

            left -= @engine.gear.enabled? ? @engine.gear.take_units(i, left) : (world.destroy(i) && 1)
          end
        end
      end

      # -- projects -------------------------------------------------------------------------------

      # Starts an activity: on a deposit (named by words), or here.
      def begin_activity(c, act, words = "", cycles: nil)
        active!
        act = activity!(act)
        raise ValidationError, "You are already busy #{doing(project_of(c))} ('stop' first)." if busy?(c)

        dep = act["mode"] == "extract" || act["mode"] == "restore" ? pick_deposit(c, act, words) : nil
        n = (cycles || act["repeat"] || 1).to_i.clamp(1, [act["repeat"].to_i, 1].max)
        proj = Project.new(id: "x#{@seq += 1}", char: c, act: act.id, dep: dep&.id, cycle: 0, cycles: n, started: now,
                           room: c.room.id)
        @projects[c.id] = proj
        begin
          begin_cycle(proj)
        rescue StandardError
          @projects.delete(c.id)
          raise
        end
        msg = format_msg(act["message"] || "You begin to #{verb(act)}#{dep ? " #{dep.name}" : ''}.", c, dep)
        c.send_text(msg) if c.respond_to?(:send_text)
        if (rm = act["room_message"]) && c.room
          c.room.broadcast(format_msg(rm, c, dep, third: true), except: c)
        end
        publish(:extraction_started, character: c, activity: act.id, deposit: dep&.id, cycles: n)
        proj
      end

      def doing(proj)
        return "" unless proj

        act = @defs.activity(proj.act)
        "#{act ? verb(act) : 'working'}ing".sub(/eing\z/, "ing")
      end

      def format_msg(text, c, dep, third: false)
        text.to_s.gsub("$n", third ? c.name : "you").gsub("$d", dep ? dep.name : "here").sub(/\A./, &:upcase)
      end

      # Checks and pays a cycle, then waits for it.
      def begin_cycle(proj)
        c = proj.char
        act = @defs.activity(proj.act) or raise ValidationError, "That activity is gone."
        dep = proj.dep && deposit_by_id(proj.dep)
        raise ValidationError, "That deposit is gone." if proj.dep && !dep

        plan = plan!(c, act, dep)
        # One resource and one tool for the whole cycle: the ones checked
        # now are the ones that pay, take the time, produce and wear.
        choose!(plan)
        pay_fee!(c, dep, 0) if dep && dep.dig_fee("per").to_s == "cycle"
        spend_costs!(c, act, plan)
        proj.cycle += 1
        secs = cycle_seconds(c, act, dep, plan)
        proj.ends = now + secs
        proj.res = plan[:choice] && plan[:choice][0].id
        proj.tool = plan_tool(plan)&.first&.id
        proj.task = @engine.scheduler.after(secs, owner: :extraction, name: "extraction.cycle") { finish_cycle(proj) }
        save_project(proj)
        protocol_dirty(c)
      end

      # The resource a cycle works (weighted by the deposit's composition,
      # among those this character can take now) and its tool.
      def choose!(plan)
        return plan if plan[:resources].empty?

        plan[:choice] ||= pick_weighted(plan[:resources].map { |r| [r, r[1]] })
        plan
      end

      def plan_tool(plan) = plan[:tool] || plan[:choice]&.last

      # At the end of a cycle: the same resource with the same tool, still
      # allowed and at hand (else the cycle yields nothing).
      def same_choice!(plan, proj)
        return plan unless proj.res

        hit = plan[:resources].find { |r| r[0].id == proj.res && (proj.tool.nil? || r[3]&.first&.id == proj.tool) }
        unless hit
          res = @defs.resource(proj.res)
          raise ValidationError, "You can no longer #{verb(@defs.activity(proj.act))} #{res ? res.name.downcase : 'that'} as you began."
        end
        plan[:choice] = hit
        plan
      end

      def cycle_seconds(c, act, dep, plan)
        base = (act["seconds"] || policy("seconds")).to_f
        tool = plan_tool(plan)
        speed = tool ? (tool[1]["extraction"]["speed"] || 1).to_f : 1.0
        skill = stat_value(c, act["skill"])
        diff = (dep ? dep["difficulty"].to_f : 0) + act["difficulty"].to_f
        secs = base / [speed, 0.05].max * (1 + ([diff - skill, 0].max / 200.0))
        vals = formula(act, { "seconds" => secs }, c, dep)
        [vals["seconds"].to_f, 0.0].max
      end

      def formula(act, vals, c, dep)
        name = act["formula"] or return vals
        hook = @defs.hooks[:formulas][name] or return vals
        out = guarded("extraction_formula #{name}") { hook.call(vals.merge("character" => c&.name, "deposit" => dep&.id, "activity" => act.id), api) }
        return vals unless out.is_a?(Hash)

        vals.merge(out.transform_keys(&:to_s).select { |k, v| vals.key?(k) && v.is_a?(Numeric) && v.finite? })
      end

      def finish_cycle(proj)
        return unless @projects[proj.char.id].equal?(proj)

        c = proj.char
        act = @defs.activity(proj.act)
        dep = proj.dep && deposit_by_id(proj.dep)
        unless act && c.online? && c.room&.id == proj.room && (!proj.dep || dep)
          return interrupt(c, act ? "you are no longer there" : "it can no longer be done")
        end

        result = begin
          plan = same_choice!(plan!(c, act, dep, costs: false), proj)
          case act["mode"]
          when "extract" then extract_cycle(c, act, dep, plan)
          when "restore" then restore_cycle(c, act, dep, plan)
          else discovery_cycle(c, act, plan)
          end
        rescue ValidationError => e
          c.send_text(e.message) if c.respond_to?(:send_text)
          return stop_project(c, reason: :failed, quiet: true)
        end
        if result == :interrupted
          stop_project(c, reason: :hazard, quiet: true)
        elsif proj.cycle < proj.cycles && @projects[c.id].equal?(proj) && (!dep || dep.remaining >= 1 || act["mode"] != "extract")
          begin
            begin_cycle(proj)
          rescue ValidationError => e
            c.send_text(e.message) if c.respond_to?(:send_text)
            stop_project(c, reason: :done, quiet: true)
          end
        else
          c.send_text(format_msg(act["done"], c, dep)) if act["done"] && c.respond_to?(:send_text)
          stop_project(c, reason: :done, quiet: true)
        end
      end

      def stop_project(c, reason: :stopped, quiet: false)
        proj = @projects.delete(c.respond_to?(:id) ? c.id : c.to_s) or return nil
        proj.task&.cancel!
        pr = person(c)
        if pr.proj
          pr.proj = nil
          dirty_person!(pr)
        end
        if !quiet && c.respond_to?(:send_text)
          c.send_text("You stop #{doing(proj)}.")
        end
        publish(:extraction_stopped, character: c, activity: proj.act, deposit: proj.dep, reason: reason, cycles: proj.cycle)
        protocol_dirty(c)
        proj
      end

      def interrupt(c, why)
        proj = project_of(c) or return nil
        c.send_text("You stop #{doing(proj)}: #{why}.") if c.respond_to?(:send_text) && c.online?
        stop_project(c, reason: :interrupted, quiet: true)
      end

      # Kept with the character, so a hot reboot finds it.
      def save_project(proj)
        pr = person(proj.char)
        pr.proj = { "act" => proj.act, "dep" => proj.dep, "res" => proj.res, "tool" => proj.tool, "cycle" => proj.cycle,
                    "cycles" => proj.cycles, "room" => proj.room,
                    "ends" => proj.ends.round(1), "started" => proj.started.round(1) }.compact
        dirty_person!(pr)
      end

      # After a hot reboot: the project carries on for the time it had
      # left (that cycle's costs were paid). After a crash or a new login,
      # it is dropped: nothing was delivered for it.
      def resume(c, copyover:)
        pr = person(c)
        h = pr.proj or return
        pr.proj = nil
        dirty_person!(pr)
        act = @defs.activity(h["act"])
        unless copyover && act && c.room&.id == h["room"] && active?
          c.send_text("Your #{act ? act.name.downcase : 'work'} was interrupted.") if c.respond_to?(:send_text)
          return
        end
        proj = Project.new(id: "x#{@seq += 1}", char: c, act: act.id, dep: h["dep"], cycle: h["cycle"].to_i, cycles: h["cycles"].to_i,
                           started: h["started"].to_f, ends: h["ends"].to_f, room: h["room"], res: h["res"], tool: h["tool"])
        @projects[c.id] = proj
        left = (proj.ends - now).clamp(0.0, act["seconds"].to_f.nonzero? || policy("seconds").to_f)
        proj.task = @engine.scheduler.after(left, owner: :extraction, name: "extraction.cycle") { finish_cycle(proj) }
        save_project(proj)
      end

      # -- a cycle's outcome -------------------------------------------------------------------------

      def pick_weighted(pairs)
        total = pairs.sum { |_, w| w.to_f }
        return pairs.first&.first if total <= 0

        r = rng.rand * total
        pairs.each do |x, w|
          r -= w.to_f
          return x if r <= 0
        end
        pairs.last.first
      end

      # [chance, crit, amount, quality shift] and the values they came from.
      def outcome_values(c, act, dep, res, tool, env, machine: nil)
        x = tool ? (tool[1]["extraction"] || {}) : {}
        holder = tool && tool[2]
        # (a machine has its own skill; a mount's or vehicle's equipment its holder's, when it has the statistic)
        skill = if machine then machine["skill"].to_f
                elsif holder && !holder.equal?(c) && (hv = stat_value(holder, act["skill"])).positive? then hv
                else stat_value(c, act["skill"])
                end
        diff = dep["difficulty"].to_f + res["difficulty"].to_f + act&.[]("difficulty").to_f
        power = tool ? (x["power"] || 1).to_f : 1.0
        rank = tool ? tool[1]["rank"].to_f : 0.0
        deg = dep.state&.deg.to_f
        p = policy("base_chance").to_f + ((skill - diff) / 100.0) + ((power - 1) * 0.1) + (rank * 0.02)
        chance = p.clamp(policy("min_chance").to_f, policy("max_chance").to_f)
        crit = (policy("crit_chance").to_f + ([skill - diff, 0].max / 400.0)).clamp(0.0, 0.5)
        lo, hi = Array(res["yield"] || [1, 1]).map(&:to_f)
        base = lo + (rng.rand * (hi - lo))
        eff = tool ? (x["efficiency"] || 1).to_f : 1.0
        amount = base * eff * (1 + ([skill - diff, 0].max / 200.0 * policy("skill_yield").to_f)) * env * (1 - (deg * 0.5))
        shift = ((skill - diff) / policy("quality_skill").to_f) + (rank * 0.5) + (machine ? machine["quality"].to_f : 0) -
                decline_steps(dep) - (deg * 2)
        vals = { "skill" => skill, "difficulty" => diff, "power" => power, "efficiency" => eff, "tool_rank" => rank,
                 "environment" => env, "degradation" => deg, "chance" => chance, "crit" => crit, "amount" => amount,
                 "quality_shift" => shift, "max_yield" => (x["max_yield"] || 0).to_f }
        act ? formula(act, vals, c, dep) : vals
      end

      def round_random(f) = f.floor + (rng.rand < (f - f.floor) ? 1 : 0)

      # A quality tier: the distribution, then the shift.
      def roll_quality(dep, res, shift)
        tiers = @defs.qualities
        return nil if tiers.empty?

        weights = dep["quality"] || res["qualities"] || {}
        pairs = tiers.map { |q| [q, weights[q.id].to_f] }
        pairs = tiers.map { |q| [q, q["rank"].to_i.zero? ? 1.0 : 0.0] } if pairs.sum { |_, w| w }.zero?
        pairs = tiers.map { |q| [q, 1.0] } if pairs.sum { |_, w| w }.zero?
        base = tiers.index(pick_weighted(pairs))
        tiers[(base + round_random(shift.abs) * (shift.negative? ? -1 : 1)).clamp(0, tiers.size - 1)]
      end

      def roll_purity(res, shift, deg)
        lo, hi = Array(res["purity"] || [100, 100]).map(&:to_f)
        (lo + (rng.rand * (hi - lo)) + (shift * 5) - (deg * 20)).clamp(0.0, 100.0).round(1)
      end

      def extract_cycle(c, act, dep, plan)
        res, _, ef, tool = plan[:choice] || choose!(plan)[:choice]
        env = plan[:env] * ef
        vals = outcome_values(c, act, dep, res, tool, env)
        success = rng.rand < vals["chance"]
        crit = success && rng.rand < vals["crit"]
        hazards(c, act, dep, res, success ? (crit ? "critical" : "success") : "failure") == :interrupt and return :interrupted
        unless success
          c.send_text("You fail to #{verb(act)} anything this time.") if c.respond_to?(:send_text)
          wear_tool(tool, act)
          publish(:extraction_failed, character: c, activity: act.id, deposit: dep.id, resource: res.id)
          return :failed
        end
        amount = vals["amount"]
        amount *= policy("crit_multiplier").to_f if crit
        n = [round_random(amount), 1].max
        n = [n, vals["max_yield"].to_i].min if vals["max_yield"].to_i.positive?
        got = take(c, dep, res, n, vals["quality_shift"] + (crit ? 1 : 0), by: c, activity: act)
        wear_tool(tool, act)
        advance(c, act)
        if got[:units].positive?
          extras(c, dep, res)
          msg = "You #{verb(act)} #{got[:units]} #{res.name.downcase}#{got[:quality] ? " (#{got[:quality].name.downcase})" : ''}" \
                "#{crit ? ', a fine haul' : ''}."
          msg += " #{got[:dropped]} fall#{'s' if got[:dropped] == 1} at your feet." if got[:dropped].positive?
          msg += " You can't carry #{got[:refused]} more." if got[:refused].positive?
          c.send_text(msg) if c.respond_to?(:send_text)
        elsif c.respond_to?(:send_text)
          c.send_text(got[:refused].positive? ? "You can't carry any more." : "There is nothing left to take.")
        end
        crit ? :critical : :success
      end

      # Takes n units of a resource out of a deposit, as items delivered to
      # a character (or a machine's store, with into: nil). The deposit loses
      # exactly what is delivered or dropped: nothing for what is refused.
      def take(c, dep, res, n, shift, by:, activity: nil, deliver: true)
        s = state!(dep)
        settle(dep)
        n = [n, s.q.floor].min
        return { units: 0, dropped: 0, refused: 0 } if n <= 0

        fees = c.is_a?(Character) ? unit_fees(c, dep, n) : []
        unless fees.empty?
          # (paid for what is taken, once delivered: checked first, so it can be paid)
          need = Hash.new(0)
          fees.each { |amount, cur| need[cur] += amount }
          need.each do |cur, amount|
            have = YamiMUD.best_effort("extraction: purse") { @engine.economy.carried(c, cur) }.to_f
            next if have >= amount

            what = fees.select { |f| f[1] == cur }.map { |f| f[4] }.join(" and ")
            raise ValidationError, "You can't pay #{what} (#{amount} #{cur})."
          end
        end
        quality = roll_quality(dep, res, shift)
        purity = roll_purity(res, shift, s.deg)
        contaminated = contaminated?(dep, res)
        cont = res["contamination"] || {}
        purity = [purity - (cont["purity_loss"] || 25).to_f, 0].max.round(1) if contaminated
        ref = (contaminated && cont["item"]) || (quality && res["items"]&.[](quality.id)) || res["item"]
        props = item_props(res, dep, quality, purity, contaminated)
        got = if !deliver
                { delivered: n, dropped: 0, refused: 0 }
              elsif !fees.empty?
                paid_delivery(c, dep, ref, n, props)
              else
                deliver!(c, ref, n, props)
              end
        units = got[:delivered] + got[:dropped]
        consume!(dep, units, by: by)
        if units.positive?
          publish(:resource_extracted, character: c, deposit: dep.id, resource: res.id, category: res["category"], amount: units, quality: quality&.id,
                                       purity: purity, contaminated: contaminated, activity: activity&.id, items: got[:items])
        end
        { units: units, dropped: got[:dropped], refused: got[:refused], quality: quality, purity: purity, ref: ref }
      end

      # Delivery and the fee for what was delivered as one transaction (an
      # economy unit): the items are made and handed over, then the fee for
      # exactly those units is charged; if it can't be, the unit fails, the
      # items made for it are destroyed (they joined no stack meanwhile:
      # they merge once it succeeds) and the money is as it was. The
      # deposit is touched only after (Extracting#take), so a failed payment
      # leaves deposit, purse and inventory unchanged, and says why.
      def paid_delivery(c, dep, ref, n, props)
        eco = @engine.economy
        got = nil
        eco.atomic do
          @hold_merges = true
          begin
            got = deliver!(c, ref, n, props)
          ensure
            @hold_merges = false
          end
          units = got[:delivered] + got[:dropped]
          pay_unit_fees!(c, dep, units) if units.positive?
        end
        got
      end

      # The deposit's side of a take: quantity, totals, thresholds, effects.
      def consume!(dep, units, by: nil)
        return if units <= 0

        s = state!(dep)
        s.q = [s.q - units, 0.0].max
        s.out += units
        s.n += 1
        s.lx = now
        s.deg = (s.deg + (policy("degradation").to_f * units / [dep.capacity, 1].max)).clamp(0.0, 1.0)
        @stats[:extracted] += units
        (@stats_by_resource ||= Hash.new(0.0))[dep.id] += units
        if dep.capacity.positive? && dep.fraction < dep["low"].to_f && !s.low
          s.low = true
          publish(:deposit_low, deposit: dep.id, quantity: s.q)
        elsif s.low && dep.fraction >= dep["low"].to_f
          s.low = false
        end
        if s.q < 1
          if dep.kind == "exhaustible"
            s.x = true
            publish(:deposit_exhausted, deposit: dep.id, by: by)
            room_of(dep)&.broadcast("#{dep.name.sub(/\A./, &:upcase)} is worked out for good.")
          else
            publish(:deposit_depleted, deposit: dep.id, by: by)
          end
        end
        environment_effects(dep)
        dirty_deposit!(dep)
      end

      def contaminated?(dep, res)
        c = res["contamination"] or return false
        chance = c["chance"].to_f
        room = room_of(dep) || area_room(dep)
        if (map = c["conditions"]) && room && (env = @engine.environment)
          conds = YamiMUD.best_effort("extraction: conditions") { env.conditions(room) } || {}
          map.each { |n, add| chance += add.to_f if conds.key?(n.to_s) }
        end
        rng.rand < chance.clamp(0.0, 1.0)
      end

      def item_props(res, dep, quality, purity, contaminated)
        { "resource" => res.id, "quality" => quality&.id, "purity" => purity, "contaminated" => (contaminated ? true : nil),
          "source" => dep.id }.compact
      end

      # Makes n units of a prototype and hands them to a character (or
      # drops them where the deposit is). {delivered:, dropped:, refused:, items:}
      def deliver!(c, ref, n, props)
        room = c.respond_to?(:room) ? c.room : c
        out = { delivered: 0, dropped: 0, refused: 0, items: [] }
        return out.merge(refused: n) unless world.prototype(ref)

        g = @engine.gear
        gq = props["quality"] && (@defs.quality(props["quality"])&.[]("gear") || props["quality"]).to_s
        gq = nil unless gq && g.enabled? && YamiMUD.best_effort("extraction: gear quality") { g.defs.all(:quality).key?(gq) }
        left = n
        made = 0
        while left.positive? && made < policy("max_items").to_i
          qty = 1
          item = world.spawn(ref, into: room, spawned_by: "extraction") do |e|
            props.each { |k, v| e[k] = v }
            v = g.enabled? && g.gear?(e) && YamiMUD.best_effort("extraction: stack") { g.view(e) }
            if v&.stackable
              e.instance_variable_set(:@merge_later, true) if @hold_merges # (joins a stack only once paid)
              qty = [left, [v.stack_limit.to_i, 1].max].min
              Gear::ItemData.change(e) { |gd| gd["n"] = qty } if qty > 1
            end
            Gear::ItemData.change(e) { |gd| (gd["o"] ||= {})["quality"] = gq } if gq
          end
          left -= qty
          made += 1
          placed = place_output(c, item, qty)
          hold_for_unit(item) if @hold_merges && item.world
          out[:items] << item if placed != :refused && item.world
          out[placed == :refused ? :refused : (placed == :dropped ? :dropped : :delivered)] += qty
        end
        out[:refused] += left
        out
      end

      # Inside a paid delivery's economy unit: the item joins its stack only
      # if the unit succeeds, and is destroyed if it fails. (A method of its
      # own, so each callback holds its own item, never a shared variable.)
      def hold_for_unit(item)
        eco = @engine.economy
        # (only what stacks waits to join a stack; a separate item stays separate)
        eco.unit_merge(item.location, item) if item.instance_variable_defined?(:@merge_later)
        eco.on_rollback { world.destroy(item) if item.world }
      end

      # Into the character's hands; else by the overflow policy: into a
      # container they carry, on the ground, or not taken at all.
      def place_output(c, item, _count)
        return :dropped unless c.is_a?(Actor)

        begin
          world.transfer(item, c, actor: c, reason: :extraction)
          return :delivered
        rescue ValidationError
          nil
        end
        mode = policy("overflow")
        if mode == "container"
          c.items.each do |box|
            next if box.equal?(item)
            next unless @engine.gear.enabled? && @engine.gear.gear?(box) && @engine.gear.view(box).container

            begin
              world.transfer(item, box, actor: c, reason: :extraction)
              return :delivered
            rescue ValidationError
              next
            end
          end
        end
        if mode == "refuse"
          world.destroy(item)
          return :refused
        end
        :dropped # (it was made where they stand)
      end

      def wear_tool(tool, act)
        return unless tool && (g = @engine.gear).enabled? && g.gear?(tool[0])

        # (the tool's extraction wear, else its ordinary tool wear)
        amount = act["wear"].to_f * (tool[1]["extraction"]["wear"] || tool[1]["wear"] || 1).to_f
        g.degrade(tool[0], amount, by: "extraction") if amount.positive? && g.view(tool[0]).max_durability
      end

      def advance(c, act)
        a = act["advance"] or return
        rpg = @engine.rpg
        return unless rpg.enabled? && (stat = rpg.defs.find(a["stat"]))

        YamiMUD.best_effort("extraction: advance") { rpg.progress(c, stat.id, a["amount"].to_f, reason: :extraction) }
      end

      # Byproducts and rare finds (they don't come out of the deposit).
      def extras(c, dep, res)
        Array(res["byproducts"]).each { |o| extra(c, dep, res, o, rare: false) }
        Array(res["rare"]).each { |o| extra(c, dep, res, o, rare: true) }
      end

      def extra(c, dep, res, o, rare:)
        return unless rng.rand < (o["chance"] || 1).to_f

        lo, hi = Extraction.range!(o["amount"] || 1, "amount", min: 1)
        n = round_random(lo + (rng.rand * (hi - lo)))
        r2 = o["resource"] && @defs.resource(o["resource"])
        ref = o["item"] || r2&.[]("item") or return
        got = deliver!(c, ref, n, { "source" => dep.id, "resource" => r2&.id }.compact)
        name = world.prototype(ref)&.name || ref
        if rare
          c.send_text("{yellow}#{o['message'] || "A rare find: #{name}!"}{x}") if c.respond_to?(:send_text)
          publish(:rare_extraction, character: c, deposit: dep.id, resource: res.id, item: ref, amount: got[:delivered] + got[:dropped])
        elsif c.respond_to?(:send_text) && (got[:delivered] + got[:dropped]).positive?
          c.send_text("You also get #{name}.")
        end
      end

      # Hazards of the resource matching what happened. :interrupt stops the project.
      def hazards(c, act, dep, res, what)
        result = nil
        Array(res["hazards"]).each do |h|
          on = (h["on"] || "any").to_s
          next unless on == "any" || on == what || (on == "success" && what == "critical")
          next unless rng.rand < h["chance"].to_f

          c.send_text("{red}#{h['message']}{x}") if h["message"] && c.respond_to?(:send_text)
          c.room&.broadcast(h["room_message"].to_s.gsub("$n", c.name), except: c) if h["room_message"]
          if (dmg = h["damage"]) && @engine.rpg.enabled?
            dmg.each do |r, n|
              YamiMUD.best_effort("extraction: hazard") { @engine.rpg.consume(c, r, n.to_f, partial: true, reason: :hazard) }
            end
          end
          if (cond = h["condition"]) && (env = @engine.environment) && c.room
            scope = cond["scope"].to_s == "area" && c.room.area ? "area:#{c.room.area.key}" : "room:#{c.room.id}"
            YamiMUD.best_effort("extraction: hazard condition") do
              env.set_condition(scope, cond["name"].to_s, (cond["intensity"] || 50).to_i, seconds: cond["seconds"]&.to_f)
            end
          end
          publish(:extraction_hazard, character: c, deposit: dep.id, resource: res.id, hazard: h["event"] || h["message"])
          result = :interrupt if h["interrupt"]
        end
        result
      end

      # -- restoring, surveying, prospecting --------------------------------------------------------------

      def restore_cycle(c, act, dep, plan)
        s = state!(dep)
        settle(dep)
        lo, hi = Extraction.range!(act["restores"], "restores")
        add = [lo + (rng.rand * (hi - lo)), dep.capacity - s.q].min
        add = [add, 0.0].max
        s.q += add
        s.in += add
        s.deg = [s.deg - (add / [dep.capacity, 1].max), 0.0].max
        s.x = false if dep.kind != "exhaustible"
        environment_effects(dep)
        dirty_deposit!(dep)
        wear_tool(plan[:tool], act)
        advance(c, act)
        c.send_text(add.positive? ? "You #{verb(act)} #{dep.name}; it will be the better for it." : "#{dep.name.sub(/\A./, &:upcase)} needs nothing more.") if c.respond_to?(:send_text)
        publish(:deposit_restored, character: c, deposit: dep.id, amount: add)
        :success
      end

      def discovery_cycle(c, act, plan)
        tool = plan[:tool]
        skill = stat_value(c, act["skill"])
        bonus = tool ? ((tool[1]["extraction"]["power"] || 1).to_f - 1) * 10 + tool[1]["rank"].to_f * 2 : 0.0
        found = discover(c, act, skill: skill, bonus: bonus)
        lines = []
        if act["mode"] == "survey"
          visible_deposits(c).each do |dep|
            lo, hi = estimate(c, dep, bonus: bonus)
            reveal(c, dep, by: act.id, quiet: true, estimate: [lo, hi]) unless dep.hidden? && !known?(c, dep)
            lines << "#{dep.name}: #{amount_word(dep.fraction)} (#{lo == hi ? lo : "#{lo}-#{hi}"} units)"
          end
        end
        found.each { |d| lines << "Found: #{d.name}." } if act["mode"] == "prospect"
        lines << (act["mode"] == "prospect" ? "You find nothing new." : "You find nothing to work here.") if lines.empty?
        wear_tool(tool, act)
        advance(c, act)
        c.send_text(lines.join("\n")) if c.respond_to?(:send_text)
        publish(:area_surveyed, character: c, activity: act.id, room: c.room&.id, found: found.map(&:id))
        found.empty? ? :nothing : :found
      end
    end
  end
end
