# frozen_string_literal: true

module YamiMUD
  module Gear
    # Crafting (mixed into Gear::System): recipes, knowledge, stations,
    # tools, timed jobs, reservations, outcomes, outputs.
    #
    # A job is saved on the actor doing it (actor.craft_data["jobs"]),
    # together with the items it reserves (their gear "rsv") and, once it
    # completes, with what it produced. So a job, its materials and its
    # results are always written in one save: a crash can lose the last
    # moments, but never duplicate materials or results, and a job is
    # completed at most once (completed ids are kept in "done").
    module Crafting
      Plan = Struct.new(:recipe, :station, :tools, :takes, :costs, :money, :missing, :problems, :count, keyword_init: true)

      def init_crafting
        @job_index = {} # job id => [actor, job]
        @job_tasks = {}
        @station_jobs = Hash.new { |h, k| h[k] = [] }
      end

      # -- knowledge -------------------------------------------------------------------

      def knows?(actor, r)
        return true if r["discovery"] != "learn" || !actor.is_a?(Character)
        return true if Array(actor.craft_data["known"]).include?(r.id)

        if r["unlock"] && Conditions.met?(@engine, actor, r["unlock"])
          learn(actor, r.id)
          return true
        end
        false
      end

      def learn(actor, recipe_id, by: nil)
        r = @defs.recipe(recipe_id) or raise ValidationError, "There is no recipe #{recipe_id}."
        known = (actor.craft_data["known"] ||= [])
        return false if known.include?(r.id)

        known << r.id
        world.mark_dirty(actor)
        Log.audit("GEAR #{actor.name} learned #{r.id} by #{by}") if by
        events.publish(:recipe_learned, actor: actor, recipe: r.id)
        true
      end

      def forget(actor, recipe_id)
        (actor.craft_data["known"] || []).delete(recipe_id.to_s) && world.mark_dirty(actor)
      end

      # Studies a recipe item (gear "teaches"): learns it; the item is used up.
      def study(actor, item)
        v = view(item)
        rid = v.teaches or raise ValidationError, "#{item.name} teaches nothing."
        raise ValidationError, "You already know #{@defs.recipe(rid)&.name || rid}." unless learn(actor, rid)

        take_units(item, 1)
        @defs.recipe(rid)
      end

      def known_recipes(actor) = @defs.all(:recipe).values.select { |r| knows?(actor, r) }

      # -- stations and tools ------------------------------------------------------------

      # Station data of an entity: an item's gear "station", or a room's
      # prop "station" ({"type": "forge", "quality": "fine", ...}).
      def station_data(entity)
        if entity.is_a?(Item)
          view(entity).station
        elsif entity.is_a?(Room)
          entity["station"].is_a?(Hash) ? entity["station"] : nil
        end
      end

      def stations_near(actor)
        out = []
        room = actor.room
        out << room if room && station_data(room)
        room&.items&.each { |i| out << i if gear?(i) && station_data(i) }
        actor.items.each { |i| out << i if gear?(i) && station_data(i) && @defs.station(station_data(i)["type"])&.[]("portable") }
        out
      end

      def station_access?(actor, data)
        case (acc = data["access"] || "public").to_s
        when "public" then true
        when "owner" then actor.name.casecmp?(data["owner"].to_s)
        when /\Afaction:(\w+)\z/ then actor.respond_to?(:standing) && actor.standing(Regexp.last_match(1)).positive?
        when "private" then false
        else acc == actor.name.downcase
        end
      end

      def find_station(actor, r, wanted = nil)
        type = r["station"] or return [nil, nil]
        cands = stations_near(actor).select { |s| station_data(s)["type"] == type }
        cands = cands.select { |s| s.id == wanted || s.name.downcase.include?(wanted.to_s.downcase) } if wanted
        return [nil, "You need #{Appearance::Grammar.with_article(@defs.station(type)&.name&.downcase || type)} for that."] if cands.empty?

        st = cands.find { |s| station_access?(actor, station_data(s)) }
        return [nil, "You may not use #{cands.first.name}."] unless st

        sdef = @defs.station(type)
        if sdef && sdef["recipes"] && !sdef["recipes"].include?(r.id)
          return [nil, "#{st.name} can't be used for #{r.name}."]
        end
        cap = (station_data(st)["capacity"] || sdef&.[]("capacity") || 1).to_i
        return [nil, "#{st.name} is in use (#{cap} at a time)."] if @station_jobs[st.id].size >= cap

        if sdef&.[]("environment") && !Conditions.met?(@engine, actor, sdef["environment"])
          return [nil, "#{st.name} can't be used here now (#{Conditions.describe(sdef['environment'])})."]
        end
        [st, nil]
      end

      def station_rank(st)
        q = st && station_data(st)&.[]("quality")
        q ? (@defs.quality(q)&.[]("rank") || 0) : (st.is_a?(Item) ? view(st).quality_rank : 0)
      end

      # The best usable tool carried for each tag: {tag => item}.
      def find_tools(actor, tags)
        tags.to_h do |tag|
          t = actor.items.select do |i|
            gear?(i) && (v = view(i)).tool && Array(v.tool["tags"]).include?(tag) && v.functional && !ItemData.reserved(i)
          end.max_by { |i| view(i).quality_rank + view(i).tool["bonus"].to_f }
          [tag, t]
        end
      end

      # -- planning ---------------------------------------------------------------------

      def input_matches?(inp, v)
        return false if inp["item"] && v.proto_id != inp["item"]
        return false if inp["tag"] && !v.tags.include?(inp["tag"])
        return false if inp["category"] && !v.categories.include?(inp["category"])
        return false if inp["material"] && !v.materials.value?(inp["material"])
        if inp["min_quality"]
          want = @defs.quality(inp["min_quality"])&.[]("rank") || 0
          return false if v.quality_rank < want
        end
        true
      end

      def input_label(inp)
        n = inp["name"] ||
            (inp["item"] && world.prototype(inp["item"])&.name) ||
            (inp["tag"] && "anything #{inp['tag'].tr('_', ' ')}") ||
            (inp["material"] && (@defs.material(inp["material"])&.name || inp["material"])) ||
            (inp["category"] && (@defs.category(inp["category"])&.name || inp["category"]))
        "#{inp['qty'] || 1} x #{n}"
      end

      # What crafting a recipe would take now (nothing changes).
      def plan(actor, r, station: nil, count: 1, inventory: nil)
        problems = []
        problems << "You don't know how to make #{r.name}." unless knows?(actor, r)
        ok, why = Conditions.check(@engine, actor, r["requires"])
        problems << "You need #{why}." unless ok
        ok, why = Conditions.check(@engine, actor, r["environment"])
        problems << "You can't do that here (#{why})." unless ok
        st, why = find_station(actor, r, station)
        problems << why if why
        tools = find_tools(actor, Array(r["tools"]))
        tools.each { |tag, t| problems << "You need #{Appearance::Grammar.with_article(tag.tr('_', ' '))}." unless t }
        # (goods an open economy unit has already set aside are spoken for:
        # choosing them again would spend them twice)
        pool = (inventory || actor.items).select { |i| gear?(i) || i.proto_id }
                                         .reject { |i| ItemData.worn?(i) || ItemData.reserved(i) || tools.value?(i) || i.instance_variable_get(:@value_moved) }
        avail = pool.to_h { |i| [i, ItemData.qty(i)] }.compare_by_identity
        takes = []
        missing = []
        Array(r["inputs"]).each_with_index do |inp, idx|
          alts = [inp] + Array((r["substitutions"] || {})[inp["key"] || idx.to_s]).map { |a| inp.merge(a) }
          need = (inp["qty"] || 1) * count
          chosen = nil
          alts.each do |alt|
            have = avail.select { |i, q| q.positive? && input_matches?(alt, view(i)) }
            next if have.values.sum < need

            chosen = []
            left = need
            have.sort_by { |i, _| -view(i).quality_rank }.each do |i, q|
              n = [q, left].min
              chosen << [i, n, alt]
              left -= n
              break if left.zero?
            end
            break
          end
          if chosen
            chosen.each { |i, n, _| avail[i] -= n }
            takes << [idx, chosen]
          else
            missing << input_label(inp)
          end
        end
        problems << "You are missing #{missing.join(', ')}." unless missing.empty?
        costs = (r["costs"] || {}).transform_values { |n| n.to_f * count }
        unless costs.empty?
          if rpg.resources?
            costs.each do |res, n|
              have = YamiMUD.best_effort("crafting: resource check") { rpg.block(actor)&.available(res) }
              problems << "You need #{n} #{res}." if have.nil? || have < n
            end
          else
            costs = {}
          end
        end
        money = (r["money"] || {}).transform_values { |n| n.to_i * count }
        money.each { |cur, n| problems << "It costs #{n} #{cur}." if actor.respond_to?(:balance) && actor.balance(cur) < n }
        active = Array(actor.craft_data["jobs"]).size
        maxc = policy("max_concurrent_crafts")
        problems << "You are already making #{active} things." if active >= maxc
        Plan.new(recipe: r, station: st, tools: tools, takes: takes, costs: costs, money: money, missing: missing,
                 problems: problems, count: count)
      end

      # -- running ----------------------------------------------------------------------

      # Starts (or, with no duration, does) a recipe. Returns the job hash;
      # for an immediate craft, job["result"] says what came of it.
      def craft(actor, recipe_id, station: nil, count: 1, seed: nil, by: nil, inventory: nil)
        raise ValidationError, "Crafting is not enabled." unless enabled?

        r = @defs.recipe(recipe_id) || @defs.find(:recipe, recipe_id) or raise ValidationError, "There is no recipe #{recipe_id}."
        count = count.to_i.clamp(1, 100)
        pl = plan(actor, r, station: station, count: count, inventory: inventory)
        raise ValidationError, pl.problems.first unless pl.problems.empty?

        ev = events.publish(:before_craft, actor: actor, recipe: r.id, station: pl.station)
        raise ValidationError, (ev.cancel_reason || "You can't make that now.") if ev.cancelled?

        job = { "id" => YamiMUD::ID.generate("cj"), "kind" => "craft", "recipe" => r.id, "count" => count,
                "station" => pl.station&.id, "room" => actor.room&.id, "started" => now.round(3),
                "seed" => (seed || job_seed).to_i, "items" => {}, "money" => pl.money, "tools" => pl.tools.compact.transform_values(&:id) }
        begin_job(actor, job, pl)
        dur = r["duration"].to_f * count
        if dur <= 0
          complete_job(actor, job["id"])
          job
        else
          job["ends"] = (now + dur).round(3)
          schedule_job(actor, job)
          actor.send_text("You begin making #{r.name}#{" (x#{count})" if count > 1}. It will take #{dur.round}s.")
          job
        end
      end

      def job_seed
        return seed_source.call.to_i & 0x7fffffff if seed_source

        @seq = (@seq || 0) + 1
        (policy("craft_seed").to_i ^ (Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond) + @seq)) & 0x7fffffff
      end

      # Reserves everything a job needs, all or nothing.
      def begin_job(actor, job, pl)
        tokens = {}
        unless pl.costs.empty?
          rpg.atomic(op_id: job["id"]) do |a|
            pl.costs.each do |res, n|
              tok = "#{job['id']}.#{res}"
              a.on(actor).reserve(res, n, token: tok)
              tokens[res] = tok
            end
          end
        end
        unless pl.money.empty? || !actor.respond_to?(:adjust_balance)
          # The fee waits in escrow: spent when the job completes, given
          # back if it is cancelled (one ledger transaction each way).
          eco = @engine.economy
          eco.ledger.open(craft_escrow(job), kind: "escrow", name: "crafting #{job['id']}", owner: actor.id)
          pl.money.each do |cur, n|
            eco.pay(from: actor, to: craft_escrow(job), cur: cur, amount: n, type: "escrow", by: actor, fee: false,
                    op: "#{craft_escrow(job)}:#{cur}:in", meta: { "purpose" => "crafting" })
          end
          job["escrow"] = true
        end
        job["tokens"] = tokens
        pl.takes.each do |_, chosen|
          chosen.each do |item, n, _alt|
            item = split_stack(item, n) if n < ItemData.qty(item)
            change_item(item) { |g| g["rsv"] = job["id"] }
            job["items"][item.id] = n
          end
        end
        (actor.craft_data["jobs"] ||= []) << job
        @job_index[job["id"]] = [actor, job]
        @station_jobs[job["station"]] << job["id"] if job["station"]
        world.mark_dirty(actor)
        mark_crafting(actor)
        @stats[:jobs_started] += 1
        job
      end

      def schedule_job(actor, job)
        @job_tasks[job["id"]]&.cancel!
        delay = [job["ends"].to_f - now, 0].max
        @job_tasks[job["id"]] = @engine.scheduler.after(delay, owner: :gear, name: "craft #{job['id']}") do
          @job_tasks.delete(job["id"])
          complete_job(actor, job["id"]) if actor.world
        rescue StandardError => e
          Log.exception(e, "crafting job #{job['id']}")
        end
      end

      def find_job(actor, id) = Array(actor.craft_data["jobs"]).find { |j| j["id"] == id }

      # Completes a job: at most once. Returns the result hash.
      def complete_job(actor, id)
        job = find_job(actor, id) or return nil
        return nil if Array(actor.craft_data["done"]).include?(id)

        r = job["kind"] == "enhance" ? true : @defs.recipe(job["recipe"])
        reserved = job["items"].filter_map { |iid, n| (i = world.find(iid)) && ItemData.reserved(i) == id ? [i, n] : nil }
        if r.nil? || reserved.size != job["items"].size
          cancel_job(actor, id, reason: r ? "some materials are gone" : "the recipe no longer exists")
          return nil
        end
        if job["kind"] == "enhance"
          return finish_enhancement(actor, job, reserved)
        end

        rng = Random.new(job["seed"])
        tier, score = roll_outcome(actor, r, reserved.map(&:first), job, rng)
        eff = outcome_effects(r, tier)
        # 1. the job ends (in the same save as everything below)
        end_job(actor, job, done: true)
        # 2. materials
        consume = eff["consume"]
        assembled = {}
        consumed = [] # [proto, qty] of what went in (salvage looks at this)
        reserved.each do |item, n|
          inp = r["inputs"].find { |x| input_matches?(x, view(item)) }
          ItemData.change(item) { |g| g.delete("rsv") }
          if r["assemble"] && inp&.[]("part") && tier != "failure"
            assembled[inp["part"]] = embed(item)
          elsif inp && inp["consume"] == false
            item_changed(item)
          else
            used = (n * consume).ceil
            consumed << [item.proto_id, used] if used.positive? && item.proto_id
            used.positive? ? take_units(item, used) : item_changed(item)
          end
        end
        # 3. resources and tools
        (job["tokens"] || {}).each do |res, tok|
          consume.zero? ? rpg.release(actor, res, tok) : rpg.commit_reservation(actor, res, tok)
        rescue ValidationError => e
          Log.warn("crafting #{id}: #{res} reservation: #{e.message}")
        end
        (job["tools"] || {}).each_value do |tid|
          t = world.find(tid) or next
          degrade(t, (view(t).tool["wear"] || 1).to_f) if view(t).max_durability
        end
        # 4. results
        made = []
        unless tier == "failure"
          outs = eff["outputs"] || r["outputs"]
          outs.each do |o|
            next if o["chance"] && rng.rand > o["chance"].to_f

            qty = (qty_of(o, rng) * job["count"] * eff["qty"]).round
            qty = 1 if qty < 1 && tier != "failure"
            made.concat(make_items(actor, o, qty, r, job, tier, assembled, reserved, consumed))
          end
        end
        (Array(r["byproducts"]) + Array(eff["byproducts"])).each do |o|
          next if o["chance"] && rng.rand > o["chance"].to_f

          made.concat(make_items(actor, o, qty_of(o, rng) * job["count"], r, job, nil, {}, [], []))
        end
        result = { "job" => id, "recipe" => r.id, "outcome" => tier, "score" => score.round(1), "items" => made.map(&:id) }
        msg = eff["message"] || outcome_message(tier, r, made)
        actor.send_text(msg)
        events.publish(:item_crafted, actor: actor, recipe: r.id, outcome: tier, items: made, job: id)
        @stats[:"crafted_#{tier}"] += 1
        produce_for_shop(actor, made) if actor.is_a?(Mobile)
        job["result"] = result
        result
      end

      def qty_of(o, rng)
        lo, hi = o["qty"] ? Gear.range!(o["qty"], "qty") : [1, 1]
        lo == hi ? lo.to_i : rng.rand(lo.to_i..hi.to_i)
      end

      def make_items(actor, o, qty, r, job, tier, assembled, reserved, consumed)
        proto = world.prototype(o["item"]) or return []
        return [] if qty <= 0

        v0 = nil
        stack = proto["gear"].is_a?(Hash) && proto["gear"]["stackable"] == true
        n_items = stack ? 1 : qty
        Array.new(n_items) do
          item = world.spawn(o["item"], into: actor, spawned_by: "craft:#{job['id']}")
          v0 ||= view(item)
          q = tier && output_quality(r, o, reserved, tier)
          ItemData.change(item, history: ["crafted", "#{r.id} by #{actor.name}#{" (#{tier})" if tier}"]) do |g|
            g["n"] = qty if stack && qty > 1
            (g["o"] ||= {})["quality"] = q if q
            g["comp"] = assembled unless assembled.empty?
            if r["assemble"] && !assembled.empty?
              mats = assembled.to_h { |part, h| [part, (h["gear"] || {}).dig("o", "material") || world.prototype(h["proto_id"].to_s)&.dig("gear", "material")] }.compact
              g["o"]["material"] = mats unless mats.empty?
            end
            g["crafted"] = { "by" => actor.name, "recipe" => r.id, "at" => now.round, "outcome" => tier,
                             "inputs" => (consumed.empty? ? nil : consumed.map { |p, n| [p, (n.to_f / [qty, 1].max).ceil] }) }.compact
            g["name"] = generated_name(r, item, assembled) if r["name_template"]
            bind!(actor, item, v0, g) if v0.bind && v0.bind["on"] == "craft"
          end
          item_changed(item)
          merge_stack(actor, item) if stack
          item
        end
      end

      def generated_name(r, item, assembled)
        t = r["name_template"].to_s
        t.gsub(/\{(\w+)(?:\.(\w+))?\}/) do
          part = Regexp.last_match(1)
          attr = Regexp.last_match(2)
          case part
          when "name" then item.name
          when "quality" then view(item).quality&.[]("adjective") || view(item).quality&.name.to_s
          else
            h = assembled[part]
            next "" unless h

            mat = (h["gear"] || {}).dig("o", "material") || world.prototype(h["proto_id"].to_s)&.dig("gear", "material")
            attr == "material" ? (@defs.material(mat.is_a?(String) ? mat : nil)&.name || mat.to_s) : h["name"].to_s
          end
        end.squeeze(" ").strip
      end

      # -- outcomes ---------------------------------------------------------------------

      # [tier, score]. Deterministic recipes and a craft_score "random" of 0
      # give the same result every time; otherwise the job's seed does.
      def roll_outcome(actor, r, inputs, job, rng)
        cs = policy("craft_score")
        q_inputs = inputs.empty? ? 0 : inputs.sum { |i| view(i).quality_rank } / inputs.size.to_f
        tools = (job["tools"] || {}).values.filter_map { |t| world.find(t) }
        q_tool = tools.empty? ? 0 : tools.map { |t| view(t).quality_rank + view(t).tool["bonus"].to_f }.max
        q_station = station_rank(job["station"] && world.find(job["station"]))
        score = cs["base"].to_f + cs["material_quality"].to_f * q_inputs + cs["tool_quality"].to_f * q_tool +
                cs["station_quality"].to_f * q_station + cs["complexity"].to_f * r["complexity"].to_f
        score += r["deterministic"] ? cs["random"].to_f / 2 : cs["random"].to_f * rng.rand
        craft_score_rules.each do |hook|
          s = guarded("craft score") { hook.call(actor, r, score, api) }
          score = s.to_f if s.is_a?(Numeric) && s.finite?
        end
        thresholds = policy("outcomes").sort_by { |_, v| v.to_f }
        tier = thresholds.select { |_, at| score >= at.to_f }.last&.first || "failure"
        [tier, score]
      end

      DEFAULT_OUTCOMES = {
        "failure" => { "consume" => 0.5, "qty" => 0, "quality" => 0 },
        "partial" => { "consume" => 1.0, "qty" => 0.5, "quality" => -1 },
        "standard" => { "consume" => 1.0, "qty" => 1.0, "quality" => 0 },
        "high" => { "consume" => 1.0, "qty" => 1.0, "quality" => 1 },
        "exceptional" => { "consume" => 1.0, "qty" => 1.0, "quality" => 2 }
      }.freeze

      def outcome_effects(r, tier)
        DEFAULT_OUTCOMES[tier].merge((r["outcomes"] || {})[tier] || {})
      end

      def output_quality(r, o, reserved, tier)
        levels = @defs.ranked(:quality)
        return nil if levels.empty?

        base_id = o["quality"] || r["quality"]
        base = if base_id
                 @defs.quality(base_id)&.[]("rank") || 0
               elsif reserved.empty?
                 0
               else
                 (reserved.sum { |i, _| view(i).quality_rank } / reserved.size.to_f).round
               end
        rank = base + outcome_effects(r, tier)["quality"].to_i
        (levels.reverse.find { |q| (q["rank"] || 0) <= rank } || levels.first).id
      end

      def outcome_message(tier, r, made)
        names = made.group_by(&:name).map { |n, l| l.size > 1 ? "#{n} (x#{l.size})" : n }.join(", ")
        case tier
        when "failure" then "{red}Your attempt to make #{r.name} fails.{x}"
        when "partial" then "{yellow}You manage only part of #{r.name}: #{names}.{x}"
        when "high" then "{green}A fine piece of work: #{names}.{x}"
        when "exceptional" then "{bgreen}Exceptional work: #{names}!{x}"
        else "You make #{names}."
        end
      end

      # Outcome odds for a recipe and actor (sampling seeded rolls; nothing changes).
      def outcome_odds(actor, r, samples: 1000, seed: 1)
        pl = plan(actor, r)
        inputs = pl.takes.flat_map { |_, ch| ch.map(&:first) }
        job = { "tools" => pl.tools.compact.transform_values(&:id), "station" => pl.station&.id }
        rng = Random.new(seed)
        counts = Hash.new(0)
        samples.times { counts[roll_outcome(actor, r, inputs, job, rng)[0]] += 1 }
        OUTCOMES.to_h { |t| [t, (counts[t] * 100.0 / samples).round(1)] }
      end

      # -- ending, cancelling, interrupting ----------------------------------------------

      def end_job(actor, job, done:)
        actor.craft_data["jobs"].delete(job)
        actor.craft_data.delete("jobs") if actor.craft_data["jobs"].empty?
        if done
          d = (actor.craft_data["done"] ||= [])
          d << job["id"]
          d.shift while d.size > 64
        end
        @job_index.delete(job["id"])
        @job_tasks.delete(job["id"])&.cancel!
        @station_jobs[job["station"]]&.delete(job["id"]) if job["station"]
        settle_craft_money(actor, job, done: done)
        world.mark_dirty(actor)
        mark_crafting(actor)
      end

      def craft_escrow(job) = "e:craft:#{job['id']}"
      def job_alive?(id) = @job_index.key?(id.to_s)

      # A job's fee: spent (done) or given back (cancelled). Jobs started
      # before 0.20 paid at the start, so a cancelled one is refunded.
      def settle_craft_money(actor, job, done:)
        eco = @engine.economy
        if job["escrow"]
          id = craft_escrow(job)
          return unless eco.ledger.exist?(id)

          eco.ledger.balances(id).each do |cur, n|
            next unless n.positive?

            if done
              eco.destroy(from: id, cur: cur, amount: n, sink: "crafting", op: "#{id}:#{cur}:done", by: actor)
            else
              eco.pay(from: id, to: actor, cur: cur, amount: n, type: "refund", fee: false, op: "#{id}:#{cur}:back", by: actor)
            end
          end
          eco.ledger.close(id)
        elsif !done && actor.respond_to?(:adjust_balance)
          (job["money"] || {}).each { |cur, n| eco.issue(to: actor, cur: cur, amount: n.to_i, source: "refund", force: true) }
        end
      end

      # Gives back everything reserved (money too).
      def cancel_job(actor, id, reason: "cancelled", by: nil)
        job = find_job(actor, id) or raise ValidationError, "No such crafting job."
        end_job(actor, job, done: false)
        if (t = job["target"] && world.find(job["target"])) && ItemData.reserved(t) == id
          change_item(t) { |g| g.delete("rsv") }
        end
        job["items"].each_key do |iid|
          i = world.find(iid) or next
          change_item(i) { |g| g.delete("rsv") } if ItemData.reserved(i) == id
          merge_stack(actor, i) if i.location.equal?(actor) && view(i).stackable
        end
        (job["tokens"] || {}).each do |res, tok|
          rpg.release(actor, res, tok)
        rescue ValidationError
          nil # expired already: nothing held
        end
        what = @defs.recipe(job["recipe"])&.name || @defs.enhancement(job["enh"].to_s)&.name || job["recipe"]
        actor.send_text("You stop working on #{what} (#{reason}); your materials are returned.")
        Log.audit("GEAR craft #{id} of #{actor.name} cancelled by #{by}") if by
        events.publish(:craft_cancelled, actor: actor, job: id, reason: reason)
        @stats[:jobs_cancelled] += 1
        job
      end

      def pause_job(actor, job, reason)
        return if job["paused"]

        job["paused"] = [job["ends"].to_f - now, 0].max.round(3)
        job["pause_reason"] = reason
        @job_tasks.delete(job["id"])&.cancel!
        world.mark_dirty(actor)
        mark_crafting(actor)
      end

      def resume_job(actor, job)
        return unless job["paused"]

        job["ends"] = (now + job.delete("paused").to_f).round(3)
        job.delete("pause_reason")
        schedule_job(actor, job)
        world.mark_dirty(actor)
        mark_crafting(actor)
      end

      def interrupt_jobs(actor, why)
        jobs = Array(actor.craft_data["jobs"]).dup
        return if jobs.empty?

        pol = policy("interrupt")[why] || "cancel"
        jobs.each do |job|
          case pol
          when "cancel" then cancel_job(actor, job["id"], reason: why == "logout" ? "you left" : why)
          when "pause" then pause_job(actor, job, why)
          end
        end
      end

      def interrupt_on_move(actor)
        jobs = Array(actor.craft_data["jobs"])
        return if jobs.empty?

        jobs.dup.each do |job|
          st = job["station"] && world.find(job["station"])
          carried = st && carrier_of(st).equal?(actor)
          here = actor.room&.id == job["room"]
          if job["paused"] && job["pause_reason"] == "move" && here
            resume_job(actor, job)
            actor.send_text("You get back to work on #{@defs.recipe(job['recipe'])&.name}.")
            next
          end
          next if here || carried || job["station"].nil?

          case policy("interrupt")["move"]
          when "pause" then pause_job(actor, job, "move")
          when "continue" then nil
          else cancel_job(actor, job["id"], reason: "you walked away")
          end
        end
      end

      def station_lost(station)
        ids = @station_jobs[station.id].dup
        ids.each do |jid|
          actor, job = @job_index[jid]
          next unless actor

          case policy("interrupt")["station_lost"]
          when "pause" then pause_job(actor, job, "station")
          when "continue" then nil
          else cancel_job(actor, jid, reason: "#{station.name} is gone")
          end
        end
      end

      # Jobs of an actor coming into the world (login, boot, copyover).
      def resume_jobs(actor, login: false)
        Array(actor.craft_data["jobs"]).dup.each do |job|
          @job_index[job["id"]] = [actor, job]
          @station_jobs[job["station"]] << job["id"] if job["station"] && !@station_jobs[job["station"]].include?(job["id"])
          if job["paused"]
            resume_job(actor, job) if login && job["pause_reason"] == "logout" && actor.room&.id == job["room"]
            next
          end
          job["ends"] ? schedule_job(actor, job) : complete_job(actor, job["id"])
        end
      end

      def resume_all_jobs
        world.each_entity { |e| resume_jobs(e) if e.is_a?(Mobile) && e.craft_data? }
        world.players.each { |c| resume_jobs(c) if c.craft_data? }
      end

      def jobs_of(actor)
        Array(actor.craft_data["jobs"]).map do |j|
          r = @defs.recipe(j["recipe"]) || (j["enh"] && @defs.enhancement(j["enh"]))
          left = j["paused"] || (j["ends"] ? [j["ends"] - now, 0].max : 0)
          total = (r&.[]("duration").to_f * j["count"].to_i)
          { "id" => j["id"], "kind" => j["kind"], "recipe" => j["recipe"], "name" => r&.name || j["recipe"],
            "remaining" => left.round(1), "progress" => total.positive? ? (100 * (1 - left / total)).clamp(0, 100).round : 100,
            "paused" => !j["paused"].nil?, "reason" => j["pause_reason"] }
        end
      end

      # -- NPC production ---------------------------------------------------------------

      # An NPC makes something with what it has (its inventory, or its
      # shop's stock of materials). Occupations call this:
      #   occupation :smith do on(:work) { |ctx| ctx.api.gear.npc_craft(ctx.npc, :iron_sword) } end
      # Abstract production (outputs without inputs) only where the policy
      # and the recipe ("abstract" tag) both allow it.
      def npc_craft(npc, recipe_id, count: 1, seed: nil)
        r = @defs.recipe(recipe_id) or raise ValidationError, "There is no recipe #{recipe_id}."
        shop = shop_of(npc)
        pulled = []
        if shop && !Array(r["inputs"]).empty?
          pl = plan(npc, r, count: count)
          unless pl.missing.empty?
            Array(r["inputs"]).each do |inp|
              next unless inp["item"]

              need = (inp["qty"] || 1) * count
              have = npc.items.select { |i| i.proto_id == inp["item"] && !ItemData.reserved(i) }.sum { |i| ItemData.qty(i) }
              short = need - have
              next unless short.positive?
              next unless @engine.gameplay.economy.consume_stock!(shop, inp["item"], short)

              short.times { pulled << world.spawn(inp["item"], into: npc, spawned_by: "stock:#{shop.key}") }
            end
          end
        end
        if Array(r["inputs"]).empty? && Array(r["tags"]).include?("abstract") && !policy("abstract_production")
          raise ValidationError, "abstract production is not allowed (gear_policy abstract_production)"
        end
        craft(npc, r.id, count: count, seed: seed)
      rescue ValidationError
        # Put back what was taken from stock for an attempt that could not start.
        pulled.each do |i|
          next unless i.world

          @engine.gameplay.economy.produced!(shop, i.proto_id, 1)
          world.destroy(i)
        end
        raise
      end

      def shop_of(npc)
        return nil unless npc.respond_to?(:proto_id) && npc.proto_id && @engine.gameplay

        Array(@engine.gameplay.shops_by_keeper[npc.proto_id]).first
      end

      # A merchant's products join its stock (up to its max_stock).
      def produce_for_shop(npc, made)
        shop = shop_of(npc) or return
        made.group_by(&:proto_id).each do |proto, items|
          n = @engine.gameplay.economy.produced!(shop, proto, items.sum { |i| ItemData.qty(i) })
          items.each do |i|
            break unless n.positive?

            q = ItemData.qty(i)
            take = [q, n].min
            take_units(i, take)
            n -= take
          end
        end
      end
    end
  end
end
