# frozen_string_literal: true

module YamiMUD
  module Construction
    # Construction projects (mixed into Construction::System). Docs:
    # docs/CONSTRUCTION.md#projects.
    #
    # A project is a blueprint planned at a site: planned (the site and
    # its direction are reserved, nothing is paid), active (its stages are
    # supplied, paid, worked and timed in order), completed (the structure
    # stands) or cancelled. Each stage needs its materials, its money, its
    # work and then its time; with none of them it completes at once.
    #
    # Nothing is used twice and nothing is lost: delivered materials are
    # the very units, held in the economy's escrow until their stage
    # completes (then used up, in the same unit that marks the stage
    # done); money is held in escrow the same way, and paid on then; a
    # cancelled project gives back what its unfinished stage holds. The
    # last stage and the structure it makes are one unit: a project
    # completes once, or not at all.
    module Projects
      def vault_ref(p) = "construction-#{p['id']}"
      def equip_ref(p) = "construction-eq-#{p['id']}"
      def escrow = eco.treasury!(eco.treasury_id("construction_escrow"))
      def money(cur, n) = YamiMUD.best_effort("construction: money") { eco.fmt(cur, n.to_i) } || "#{n.to_i} #{cur}"
      def currency_at(room, cur = nil) = (cur || YamiMUD.best_effort("construction: currency") { eco.default_currency(room) }).to_s
      def proto_name(ref) = world.prototype(ref)&.name || ref.to_s

      def current_stage(p) = p["stages"][p["stage"].to_i]

      def stage_needs(s)
        (s["materials"] || {}).to_h { |ref, n| [ref, [n.to_i - (s["delivered"] || {})[ref].to_i, 0].max] }.select { |_, n| n.positive? }
      end

      def stage_owed(s) = [(s.dig("cost", "amount") || 0).to_f.ceil - s["paid"].to_i, 0].max
      def stage_supplied?(s) = stage_needs(s).empty? && stage_owed(s).zero?
      def work_left(s) = [s["work"].to_f - s["worked"].to_f, 0.0].max
      def stage_worked?(s) = work_left(s) <= 1e-9

      # How far a project is, 0 to 1 (each stage counts the same; within a
      # stage, the share of its materials, money and work that is in).
      def progress_of(p)
        n = p["stages"].size
        done = p["stage"].to_i
        return 1.0 if done >= n

        (done + stage_progress(p["stages"][done])) / n.to_f
      end

      def stage_progress(s)
        parts = []
        need = (s["materials"] || {}).values.sum(&:to_i)
        parts << ((s["delivered"] || {}).values.sum(&:to_i) / need.to_f).clamp(0.0, 1.0) if need.positive?
        cost = (s.dig("cost", "amount") || 0).to_f
        parts << (s["paid"].to_i / cost).clamp(0.0, 1.0) if cost.positive?
        parts << (s["worked"].to_f / s["work"].to_f).clamp(0.0, 1.0) if s["work"].to_f.positive?
        if s["seconds"].to_f.positive?
          parts << (s["ready_at"] ? (1.0 - ((s["ready_at"].to_f - now) / s["seconds"].to_f)).clamp(0.0, 1.0) : 0.0)
        end
        parts.empty? ? 0.0 : parts.sum / parts.size
      end

      # Seconds until it is done, if that can be told: the work left at
      # the hired rate and the stages' own time, supposing later stages
      # are supplied as they come (nil: this stage waits on materials or
      # money, or there is work nobody is hired for).
      def eta_of(p)
        return nil unless p["status"] == "active"

        rate = Array(p["workers"]).sum { |w| w["rate"].to_f } / 3600.0
        total = 0.0
        p["stages"][p["stage"].to_i..].each_with_index do |s, i|
          return nil if i.zero? && !stage_supplied?(s)

          w = work_left(s)
          if w.positive?
            return nil unless rate.positive?

            total += w / rate
          end
          total += s["ready_at"] ? [s["ready_at"].to_f - now, 0].max : s["seconds"].to_f
        end
        total
      end

      def manages_project?(c, p)
        staff?(c) || (c.is_a?(Character) && (p.dig("by", "id") == c.id || acts_for?(c, p["owner"])))
      end

      def may_contribute?(c, p)
        manages_project?(c, p) || p["public"] == true || (p["contributors"] || {}).key?(c.id)
      end

      def manage!(c, p)
        raise ValidationError, "#{p['name']} isn't your project." unless manages_project?(c, p)
      end

      def live!(p)
        raise ValidationError, "#{p['name']} is #{p['status']}." unless live_project?(p)
      end

      def at_site!(c, p)
        raise ValidationError, "#{p['name']} is being built at #{world.room(p['site'])&.name || 'another place'}." unless c.room&.id == p["site"]
      end

      def new_stages(bp, upgrade: false, percent: 100.0)
        f = percent.to_f / 100.0
        Registry.stages_of(bp, upgrade: upgrade).map do |s|
          out = Gear.deep_copy(s)
          out["materials"] = out["materials"].transform_values { |n| [(n * f).ceil, 1].max } if out["materials"] && f != 1.0
          out["cost"]["amount"] = (out["cost"]["amount"].to_f * f).ceil if out["cost"] && f != 1.0
          out["work"] = (out["work"].to_f * f).round(3) if out["work"] && f != 1.0
          out.merge("delivered" => {}, "worked" => 0.0, "paid" => 0, "payments" => [])
        end
      end

      # -- planning --------------------------------------------------------------------------------

      # Plans `bp` where c stands. Nothing is paid yet; the site (and the
      # direction, and the ground its rooms would take) is reserved.
      def plan!(c, bp, room = c.room, dir: nil, owner: nil, target: nil, public: false, name: nil)
        active!
        ctx = site_context!(c, bp, room, owner: owner, dir: dir, target: target, public: public)
        n = Array(bp["rooms"]).size
        if ctx["property"] && n.positive? && (pr = props.estate(ctx["property"])) && !staff?(c)
          planned = live_projects.sum { |x| x["property"] == pr.id ? x["rooms_n"].to_i : 0 }
          raise ValidationError, "#{pr.name} has room for no more than #{props.max_rooms(pr)} rooms." if pr.rooms.size + planned + n > props.max_rooms(pr)
        end
        name = name.to_s.strip.empty? ? bp.name : Construction.name!(name, "The name")
        p = base_project(c, bp, room, "build", name).merge(ctx.compact).merge(
          "public" => public ? true : false, "rooms_n" => n, "space" => room.area ? world.map_space(room.area) : nil,
          "stages" => new_stages(bp)
        ).compact
        p["host"] = ctx["host"] if bp["kind"] == "expansion" || ctx["host"]
        record_project!(c, p)
      end

      def base_project(c, bp, room, kind, name)
        { "id" => next_id("p"), "blueprint" => bp.id, "kind" => kind, "work" => bp["kind"].to_s, "name" => name,
          "by" => { "id" => c.id, "name" => c.name }, "site" => room.id, "status" => "planned", "stage" => 0,
          "contributors" => {}, "contrib" => {}, "workers" => [], "held" => {}, "spent" => {}, "ops" => 0,
          "created" => now.round, "updated" => now.round, "history" => [] }
      end

      def record_project!(c, p)
        unit do
          add_record!(@projects, p)
          history!(p, "planned", by: actor_ref(c))
          audit!(:project_planned, by: c, project: p["id"], blueprint: p["blueprint"], site: p["site"], owner: p["owner"], kind: p["kind"])
          publish(:construction_planned, project: p["id"], blueprint: p["blueprint"], site: p["site"], owner: p["owner"], by: c, kind: p["kind"])
        end
        reindex_projects!
        refresh_site_protocols(p["site"])
        p
      end

      # Plans the upgrade of a structure to one of its blueprint's upgrades.
      def plan_upgrade!(c, st, bp2)
        active!
        require!(c, st, "build")
        bp = @defs.blueprint(st["blueprint"])
        raise ValidationError, "#{st['name']} can't become #{bp2.name}." unless Array(bp&.[]("upgrades")).include?(bp2.id)

        idle_structure!(st)
        raise ValidationError, "#{st['name']} is in ruins: rebuild it first." if st["state"] == "ruined"

        site = structure_land!(c, bp2, st)
        hook_requirement!(c, bp2, site)
        new = Array(bp2["rooms"]).count { |r| !(st["room_keys"] || {}).key?(r["key"].to_s) }
        raise ValidationError, "#{bp2.name} has more rooms than a structure may (#{policy('max_rooms_per_structure')})." if Array(st["rooms"]).size + new > policy("max_rooms_per_structure").to_i && !staff?(c)

        p = base_project(c, bp2, site, "upgrade", "#{st['name']}: #{bp2.name}").merge(
          "structure" => st["id"], "owner" => st["owner"], "place" => st["place"], "property" => st["property"], "zone" => st["zone"],
          "rooms_n" => new, "from" => bp.id, "stages" => new_stages(bp2, upgrade: true)
        ).compact
        record_project!(c, p)
      end

      # Plans the rebuilding of a structure in ruins (a share of its cost).
      def plan_rebuild!(c, st)
        active!
        require!(c, st, "build")
        raise ValidationError, "#{st['name']} still stands: repair it ('build repair')." unless st["state"] == "ruined"

        idle_structure!(st)
        bp = blueprint_of!(st)
        site = structure_land!(c, bp, st)
        p = base_project(c, bp, site, "rebuild", "#{st['name']}: rebuilding").merge(
          "structure" => st["id"], "owner" => st["owner"], "place" => st["place"], "property" => st["property"], "zone" => st["zone"],
          "rooms_n" => 0, "stages" => new_stages(bp, percent: policy("rebuild_percent"))
        ).compact
        record_project!(c, p)
      end

      def idle_structure!(st)
        busy = live_projects.find { |p| p["structure"] == st["id"] }
        raise ValidationError, "#{busy['name']} is under way already." if busy
      end

      def blueprint_of!(st) = @defs.blueprint(st["blueprint"]) || raise(ValidationError, "#{st['name']}'s blueprint (#{st['blueprint']}) is no longer defined.")

      # -- starting and contributors -------------------------------------------------------------

      def start!(c, p)
        active!
        manage!(c, p)
        raise ValidationError, "#{p['name']} is #{p['status']} already." unless p["status"] == "planned"

        changes = revalidate!(p, c)
        unit(p) do
          apply_revalidation!(p, changes)
          p["status"] = "active"
          p["started"] = now.round
          p["updated"] = now.round
          current_stage(p)["started"] = now.round
          history!(p, "started", by: actor_ref(c))
          audit!(:project_started, by: c, project: p["id"])
          publish(:construction_started, project: p["id"], by: c)
        end
        advance!(p)
        refresh_site_protocols(p["site"])
        p
      end

      # -- authority, checked again ------------------------------------------------------------

      # Everything that had to hold when a project was planned, asked
      # again of `c` as things stand now: the property's owners and
      # permissions, the territory's policy and permits, the authority to
      # act for a faction or organisation, the host structure's `build`,
      # the blueprint's requirements, the zone, and where it would go (both
      # ends of a barrier or a link). The land must still be whose it was
      # and what it was (`adopt`: c takes the project on as the land is
      # now). An upgrade or a rebuilding must still be possible, and the
      # land under the structure must still take building. Raises why not.
      #
      # Nothing is changed here. It returns what the project's record of
      # the land would have to become ({} when nothing: the zone or the
      # way back may differ; with `adopt`, whose it is and what it is too),
      # for the caller to apply once everything has passed.
      def revalidate!(p, c, adopt: false)
        bp = @defs.blueprint(p["blueprint"]) or raise ValidationError, "Its blueprint (#{p['blueprint']}) is no longer defined."
        changes = {}
        if p["structure"]
          changes = revalidate_structure_project!(p, c, bp, adopt)
        else
          room = world.room(p["site"].to_s) or raise ValidationError, "Its site is gone."
          word = p["place"] == "property" || p["host"] ? nil : p["owner"]
          word = nil if adopt && !p["public"] && !acts_for?(c, p["owner"].to_s)
          ctx = site_context!(c, bp, room, owner: word, dir: p["dir"], target: p["target"], public: p["public"], project: p)
          changed = %w[place owner property host].find { |k| ctx[k].to_s != p[k].to_s }
          if changed && !adopt
            raise ValidationError, "the land #{p['name']} was planned on has changed (#{changed == 'owner' ? 'whose it is' : changed})"
          end
          (changed ? %w[place owner property host zone rev] : %w[zone rev]).each { |k| changes[k] = ctx[k] if ctx[k].to_s != p[k].to_s }
        end
        if bp["requires"]
          ok, why = Gear::Conditions.check(@engine, c, bp["requires"], room: world.room(p["site"].to_s))
          raise ValidationError, "#{c.name} doesn't meet what #{bp.name} asks: #{why}." unless ok
        end
        changes
      end

      # Writes down what a revalidation that passed found.
      def apply_revalidation!(p, changes)
        return if changes.nil? || changes.empty?

        changes.each { |k, v| v.nil? ? p.delete(k) : p[k] = v }
        project_dirty!(p)
      end

      # The land under a structure, asked again of c: the world's
      # prohibition (at both ends of a barrier or a link), then the
      # territory's construction policy and permits (through the property,
      # for a structure on one). Owning a structure, or holding its
      # `build`, excuses nobody from either.
      def structure_land!(c, bp, st)
        site = site_of(st) or raise ValidationError, "#{st['name']} has lost its site."
        ends = [site, st["target"] && world.room(st["target"].to_s)].compact
        ends.each { |r| world_prohibition!(r) }
        if (pr = property_of(st))
          ok, why, = props.permit(c, "remodel", site, quiet: true)
          raise ValidationError, why || "#{pr.name} isn't yours to build on." unless ok
        else
          ends.each { |r| world_refusal!(c, bp, r) }
        end
        site
      end

      # Whether an upgrade or a rebuilding is still possible at all (nil:
      # it is). Asked of every project, forced or not.
      def eligibility_refusal(p, bp = @defs.blueprint(p["blueprint"]))
        st = structure(p["structure"]) or return "The structure it works on is gone."
        if p["kind"] == "upgrade"
          cur = blueprint_for(st)
          return "#{st['name']} is no longer #{@defs.blueprint(p['from'])&.name || p['from']}." unless st["blueprint"] == p["from"]
          return "#{st['name']} can no longer become #{bp&.name || p['blueprint']}." unless bp && Array(cur&.[]("upgrades")).include?(bp.id)
          return "#{st['name']} is in ruins: rebuild it first." if st["state"] == "ruined"
        elsif st["state"] != "ruined"
          return "#{st['name']} stands again: it needs no rebuilding."
        end
        nil
      end

      def revalidate_structure_project!(p, c, bp, adopt)
        st = structure(p["structure"]) or raise ValidationError, "The structure it works on is gone."
        raise ValidationError, "#{c.name} may not build on #{st['name']}." unless can?(c, st, "build")

        changes = {}
        if st["owner"].to_s != p["owner"].to_s || st["property"].to_s != p["property"].to_s
          raise ValidationError, "#{st['name']} has changed hands" unless adopt

          changes["owner"] = st["owner"]
          changes["property"] = st["property"]
        end
        site = structure_land!(c, bp, st)
        (why = eligibility_refusal(p, bp)) && raise(ValidationError, why)
        hook_requirement!(c, bp, site) if p["kind"] == "upgrade"
        changes
      end

      # What no authority overrides (nil: nothing stands in the way): the
      # world's prohibition at the site and at the far end, and whether an
      # upgrade or a rebuilding is still possible. A project staff have
      # forced answers to these too.
      def absolute_refusal(p)
        [p["site"], p["target"]].compact.each do |rid|
          r = world.room(rid.to_s) or next
          return "Building isn't allowed at #{r.name}" if world_prohibition?(r)
        end
        if p["structure"]
          why = eligibility_refusal(p)
          return why.sub(/\.\z/, "") if why

          st = structure(p["structure"])
          t = st && st["target"] && world.room(st["target"].to_s)
          return "Building isn't allowed at #{t.name}" if t && world_prohibition?(t)
        end
        nil
      end

      # The planner as they are now: in the game, or as saved (an owner
      # who is away still answers for their project).
      def project_actor(p)
        props.character_for(p.dig("by", "id"), p.dig("by", "name"))
      end

      # Why the planner may no longer have this built (nil: they may).
      # A project forced by staff answers to staff.
      def authority_refusal(p)
        return nil if p["forced"]

        c = project_actor(p) or return "#{p.dig('by', 'name')}, who planned it, is gone ('build takeover')"
        apply_revalidation!(p, revalidate!(p, c))
        nil
      rescue ValidationError => e
        e.message.sub(/\AYou /, "#{p.dig('by', 'name')} ").sub(/\.\z/, "")
      end

      # Someone else who manages a project answers for it from now on (its
      # planner has left, or lost the right to build there). They must
      # pass every check themselves, as the land is now.
      def take_over!(c, p)
        active!
        manage!(c, p)
        live!(p)
        raise ValidationError, "#{p['name']} is yours already." if p.dig("by", "id") == c.id && !p["blocked"]

        # (everything is asked first; only when all of it has passed is anything written)
        changes = revalidate!(p, c, adopt: true)
        was = p["by"]
        apply_revalidation!(p, changes)
        p["by"] = { "id" => c.id, "name" => c.name }
        p.delete("blocked")
        p.delete("retry_at")
        p["updated"] = now.round
        history!(p, "taken_over", by: actor_ref(c), from: was["name"])
        audit!(:project_taken_over, by: c, project: p["id"], from: was["id"])
        publish(:construction_taken_over, project: p["id"], by: c, from: was["id"], owner: p["owner"])
        reindex_projects!
        advance!(p)
        p
      end

      def add_contributor!(c, p, who)
        manage!(c, p)
        live!(p)
        raise ValidationError, "#{p['name']} has as many contributors as it may." if p["contributors"].size >= policy("max_contributors").to_i

        p["contributors"][who.id] = who.name
        history!(p, "contributor", who: who.name, by: actor_ref(c))
        true
      end

      def remove_contributor!(c, p, who_id)
        manage!(c, p)
        gone = p["contributors"].delete(who_id.to_s)
        project_dirty!(p)
        !gone.nil?
      end

      def contrib_of(p, c)
        p["contrib"][c.id] ||= { "name" => c.name, "materials" => {}, "work" => 0.0, "money" => 0 }
      end

      # -- materials and money -------------------------------------------------------------------

      # Hands in materials (one kind, or everything the stage still needs
      # that c carries) and money towards the current stage. Never more
      # than the stage needs. Returns {"materials" => {proto => n}, "money" => n}.
      def contribute!(c, p, proto: nil, qty: nil, money: nil)
        active!
        raise ValidationError, "#{p['name']} hasn't been started ('build start')." unless p["status"] == "active"
        raise ValidationError, "#{p['name']} isn't yours to contribute to." unless may_contribute?(c, p)

        at_site!(c, p)
        s = current_stage(p)
        needs = stage_needs(s)
        owed = stage_owed(s)
        all = proto.nil? && money.nil?
        gave = { "materials" => {}, "money" => 0 }
        unit(p) do
          if proto || all
            refs = proto ? [proto.to_s] : needs.keys
            refs.each do |ref|
              need = needs[ref].to_i
              raise ValidationError, "This stage needs no #{proto_name(ref)}." if need.zero? && proto

              have = props.free_materials(c, ref).sum { |i| Gear::ItemData.qty(i) }
              n = [need, have, (qty || need).to_i].min
              raise ValidationError, "You carry no #{proto_name(ref)}." if n <= 0 && proto
              next if n <= 0

              deliver_material!(c, p, s, ref, n)
              gave["materials"][ref] = n
            end
          end
          if money || all
            cur = currency_at(c.room, s.dig("cost", "currency"))
            want = all ? owed : [money.to_f.ceil, owed].min
            raise ValidationError, "This stage needs no money." if owed.zero? && money

            want = [want, eco.carried(c, cur)].min if all
            if want.positive?
              raise ValidationError, "You need #{self.money(cur, want)}." unless eco.can_pay?(c, cur, want)

              pay_stage!(c, p, s, cur, want)
              gave["money"] = want
            end
          end
          raise ValidationError, "You carry nothing this stage needs." if gave["materials"].empty? && gave["money"].zero?

          p["updated"] = now.round
          publish(:construction_contributed, project: p["id"], by: c, materials: gave["materials"], money: gave["money"], stage: s["id"])
        end
        touch_owner!(c, p)
        advance!(p)
        gave
      end

      # The very units go into escrow for the project (split off their
      # stacks); the count is what the stage has.
      def deliver_material!(c, p, s, ref, n)
        left = n
        props.free_materials(c, ref).each do |i|
          break if left <= 0

          q = Gear::ItemData.qty(i)
          part = q > left ? @engine.gear.split_stack(i, left) : i
          vault.put(part, ref: vault_ref(p), owner: c.id, note: "materials for #{p['name']}")
          left -= Gear::ItemData.qty(part)
        end
        raise ValidationError, "You need #{n} x #{proto_name(ref)}." if left.positive?

        (s["delivered"] ||= {})[ref] = s["delivered"][ref].to_i + n
        ((p["held"] ||= {})[c.id] ||= {})[ref] = p["held"][c.id][ref].to_i + n
        m = contrib_of(p, c)["materials"]
        m[ref] = m[ref].to_i + n
      end

      def next_op(p, what)
        p["ops"] = p["ops"].to_i + 1
        "construction:#{p['id']}:#{what}:#{p['ops']}"
      end

      def pay_stage!(c, p, s, cur, amount)
        eco.pay(from: c, to: escrow, cur: cur, amount: amount, type: "payment", fee: false, op: next_op(p, "pay"),
                meta: { "for" => "construction", "project" => p["id"], "stage" => s["id"] })
        s["paid"] = s["paid"].to_i + amount
        s["currency"] = cur
        s["payments"] << { "from" => c.id, "amount" => amount }
        p["spent"][cur] = p["spent"][cur].to_i + amount
        contrib_of(p, c)["money"] += amount
      end

      # -- labour ----------------------------------------------------------------------------------

      def carried_tool?(c, tool)
        t = tool.to_s
        if t.start_with?("tag:")
          tag = t.delete_prefix("tag:")
          c.items.any? { |i| Array(i["construction_tool"]).map(&:to_s).include?(tag) }
        else
          c.items.any? { |i| i.proto_id == t }
        end
      end

      def tool_name(tool) = tool.to_s.start_with?("tag:") ? "a #{tool.to_s.delete_prefix('tag:').tr('_', ' ')}" : proto_name(tool)

      # Whether c could work on this stage now ([ok, why]).
      def work_refusal(c, p, s)
        return "The materials and money for this stage aren't all in yet." unless stage_supplied?(s)
        return "This stage needs no more work." if stage_worked?(s)

        miss = Array(s["tools"]).reject { |t| carried_tool?(c, t) }
        return "You need #{miss.map { |t| tool_name(t) }.join(' and ')}." unless miss.empty?

        if s["requires"]
          ok, why = Gear::Conditions.check(@engine, c, s["requires"])
          return "You can't do this work: #{why}." unless ok
        end
        nil
      end

      # One spell of work on the current stage. Returns the work done.
      def work!(c, p)
        active!
        raise ValidationError, "#{p['name']} hasn't been started ('build start')." unless p["status"] == "active"
        raise ValidationError, "#{p['name']} isn't yours to work on." unless may_contribute?(c, p)

        at_site!(c, p)
        s = current_stage(p)
        (why = work_refusal(c, p, s)) && raise(ValidationError, why)
        rec = contrib_of(p, c)
        wait = rec["worked_at"].to_f + policy("work_seconds").to_f - now
        raise ValidationError, "You need to catch your breath (#{wait.ceil}s)." if wait.positive? && !staff?(c)

        amount = policy("work_amount").to_f
        @defs.hooks[:labor].each do |id, hook|
          v = guarded("construction_labor #{id}") { hook.call(c, project_view(p), amount, api) }
          amount = v.to_f if v.is_a?(Numeric)
        end
        amount = amount.clamp(0.0, work_left(s))
        raise ValidationError, "Your work adds nothing here." unless amount.positive?

        s["worked"] = (s["worked"].to_f + amount).round(6)
        rec["work"] = (rec["work"].to_f + amount).round(6)
        rec["worked_at"] = now.round(3)
        p["updated"] = now.round
        project_dirty!(p)
        publish(:construction_worked, project: p["id"], by: c, amount: amount, stage: s["id"])
        touch_owner!(c, p)
        advance!(p)
        amount
      end

      # Hires a worker (an NPC crew or a contractor, paid by the hour up
      # front) or sets equipment to work (the item is held until the
      # project ends, then returned).
      def hire!(c, p, w, hours: nil)
        active!
        manage!(c, p)
        raise ValidationError, "#{p['name']} hasn't been started ('build start')." unless p["status"] == "active"

        at_site!(c, p)
        bp = @defs.blueprint(p["blueprint"])
        allowed = Array(bp&.[]("workers")).map(&:to_s)
        raise ValidationError, "#{w.name} doesn't work on #{bp&.name || 'this'}." unless allowed.empty? || allowed.include?(w.id)

        cats = Array(w["categories"]).map(&:to_s)
        raise ValidationError, "#{w.name} doesn't do that kind of work." unless cats.empty? || cats.include?(bp&.[]("category").to_s)

        if w["requires"]
          ok, why = Gear::Conditions.check(@engine, c, w["requires"])
          raise ValidationError, "You can't hire #{w.name}: #{why}." unless ok
        end
        n = p["workers"].count { |x| x["def"] == w.id }
        raise ValidationError, "No more #{w.name.downcase} can work on #{p['name']} (#{w['max_per_project'] || 1})." if n >= (w["max_per_project"] || 1).to_i

        entry = { "id" => "w#{p['ops'].to_i + 1}", "def" => w.id, "name" => w.name, "kind" => w["kind"] || "npc", "rate" => w["rate"].to_f,
                  "by" => c.id, "since" => now.round }
        unit(p) do
          if entry["kind"] == "equipment"
            item = props.free_materials(c, w["item"]).first or raise ValidationError, "You need #{proto_name(w['item'])}."
            item = @engine.gear.split_stack(item, 1) if Gear::ItemData.qty(item) > 1
            vault.put(item, ref: equip_ref(p), owner: c.id, note: "equipment at #{p['name']}")
            entry["item"] = item.id
            p["ops"] = p["ops"].to_i + 1
          else
            h = (hours || 1).to_f
            raise ValidationError, "Hire #{w.name} for 0.1 to #{(w['max_hours'] || 24).to_f.round(1)} hours." unless h.between?(0.1, (w["max_hours"] || 24).to_f)

            wage = ((w.dig("wage", "amount") || 0).to_f * h).ceil
            cur = currency_at(c.room, w.dig("wage", "currency"))
            if wage.positive?
              raise ValidationError, "You need #{money(cur, wage)}." unless eco.can_pay?(c, cur, wage)

              pay_away!(c, cur, wage, w.dig("wage", "to"), world.room(p["site"]), next_op(p, "wage"), "construction_wage", p)
              p["spent"][cur] = p["spent"][cur].to_i + wage
              contrib_of(p, c)["money"] += wage
            else
              p["ops"] = p["ops"].to_i + 1
            end
            entry["until"] = (now + (h * 3600)).round
            entry["wage"] = wage
          end
          p["workers"] << entry
          p["updated"] = now.round
          history!(p, "hired", worker: w.id, by: actor_ref(c))
          publish(:construction_worker_hired, project: p["id"], worker: w.id, by: c)
        end
        entry
      end

      def dismiss!(c, p, wid)
        manage!(c, p)
        w = p["workers"].find { |x| x["id"] == wid.to_s || x["def"] == wid.to_s || x["name"].downcase.start_with?(wid.to_s.downcase) }
        raise ValidationError, "Nobody like that works on #{p['name']}." unless w

        unit(p) do
          return_equipment!(p, [w])
          p["workers"].delete(w)
          history!(p, "dismissed", worker: w["def"], by: actor_ref(c))
        end
        w
      end

      # Money that leaves a payer for good: to a treasury ("territory":
      # the governing territory's, where it is built), or out of the economy.
      def pay_away!(from, cur, amount, to, room, op, why, rec)
        dest = destination(room, to)
        meta = { "for" => why, (rec["id"].start_with?("p") ? "project" : "structure") => rec["id"] }
        if dest
          eco.pay(from: from, to: dest, cur: cur, amount: amount, type: "payment", fee: false, op: op, meta: meta)
        else
          eco.destroy(from: from, cur: cur, amount: amount, sink: why, op: op, meta: meta)
        end
      end

      def destination(room, to)
        to = to.to_s
        return nil if to.empty? || to == "none"

        if to == "territory"
          t = territories
          return nil unless t.active? && room

          h = t.at(room).reverse.find(&:governing?) or return nil
          return eco.treasury!(eco.treasury_id(h.treasury))
        end
        eco.treasury!(eco.treasury_id(to))
      end

      # Hired hands and machines work while their stage can be worked.
      def labor_tick!(p, dt)
        return if p["workers"].empty?

        t = now
        s = current_stage(p)
        if s && stage_supplied?(s) && !stage_worked?(s)
          hours = dt / 3600.0
          add = p["workers"].sum { |w| w["until"].nil? || w["until"].to_f > t - dt ? w["rate"].to_f * hours : 0.0 }
          add = [add, work_left(s)].min
          if add.positive?
            s["worked"] = (s["worked"].to_f + add).round(6)
            p["hired_work"] = (p["hired_work"].to_f + add).round(6)
            p["updated"] = t.round
            project_dirty!(p)
          end
        end
        gone = p["workers"].select { |w| w["until"] && w["until"].to_f <= t }
        return if gone.empty?

        p["workers"] -= gone
        project_dirty!(p)
      end

      # -- stages ----------------------------------------------------------------------------------

      # Moves a project on as far as it can go: a stage completes when its
      # materials and money are in, its work is done and its time has run.
      def advance!(p)
        return unless p["status"] == "active"
        return if (@advancing ||= {})[p["id"]]

        @advancing[p["id"]] = true
        loop do
          s = current_stage(p) or break
          break unless stage_supplied?(s) && stage_worked?(s)

          if s["seconds"].to_f.positive?
            unless s["ready_at"]
              s["ready_at"] = (now + s["seconds"].to_f).round(3)
              project_dirty!(p)
            end
            break if now < s["ready_at"].to_f
          end
          break unless complete_stage!(p, s)
        end
      ensure
        @advancing&.delete(p["id"])
      end

      # One stage, in one unit: its materials are used up, its money is
      # paid on, and (for the last stage) the structure is made. If
      # anything fails, nothing happened; the project says why and tries
      # again on a later tick.
      def complete_stage!(p, s)
        last = p["stage"].to_i == p["stages"].size - 1
        if last && (why = completion_refusal(p))
          block!(p, why)
          return false
        end
        st = nil
        unit(p, last && p["structure"] ? structure(p["structure"]) : nil, last && p["host"] ? structure(p["host"]) : nil) do
          raise ValidationError, "#{p['name']} is #{p['status']}." unless p["status"] == "active" && !s["done"]

          use_materials!(p)
          pay_out_stage!(p, s)
          s["done"] = now.round
          p["stage"] = p["stage"].to_i + 1
          p["updated"] = now.round
          p.delete("blocked")
          p.delete("retry_at")
          history!(p, "stage", stage: s["id"])
          publish(:construction_stage_completed, project: p["id"], stage: s["id"], index: p["stage"] - 1, last: last)
          if last
            st = finish_project!(p)
          else
            current_stage(p)["started"] = now.round
          end
        end
        reindex_projects! if last
        refresh_site_protocols(p["site"])
        tell_project(p, last ? "{green}#{p['name']} is finished.{x}" : "{green}#{p['name']}: #{s['name'].downcase} is done.{x}")
        true
      rescue ValidationError, ContentError => e
        block!(p, e.message)
        false
      rescue StandardError => e
        Log.exception(e, "construction project #{p['id']}")
        block!(p, "#{e.class}: #{e.message}"[0, 200])
        false
      end

      def block!(p, why)
        p["retry_at"] = (now + 60).round # (the tick asks again once a minute, not every time)
        return if p["blocked"] == why

        p["blocked"] = why
        project_dirty!(p)
        publish(:construction_blocked, project: p["id"], reason: why)
      end

      # The escrowed units are used up (released inside the unit, so a
      # failure puts them back in escrow; destroyed once it has committed).
      def use_materials!(p)
        vault.items(vault_ref(p)).each do |i|
          vault.release(i, vault.room)
          eco.after_commit { world.destroy(i) if i.world && !vault.held?(i) }
        end
        p["held"] = {}
      end

      def pay_out_stage!(p, s)
        amount = s["paid"].to_i
        return unless amount.positive?

        pay_away!(escrow, s["currency"], amount, s.dig("cost", "to"), world.room(p["site"]), "construction:#{p['id']}:#{s['id']}:done",
                  "construction", p)
      end

      # Why the last stage can't complete now (nil: it can): what was
      # checked when it was planned is checked again.
      def completion_refusal(p)
        site = world.room(p["site"].to_s) or return "its site is gone"
        bp = @defs.blueprint(p["blueprint"]) or return "its blueprint (#{p['blueprint']}) is no longer defined"
        # (what nobody's authority overrides, staff's included)
        why = absolute_refusal(p)
        return why if why

        if p["structure"]
          st = structure(p["structure"]) or return "the structure it works on is gone"
          return "#{st['name']} is no longer #{@defs.blueprint(p['from'])&.name || p['from']}" if p["kind"] == "upgrade" && st["blueprint"] != p["from"]
          return authority_refusal(p) if p["kind"] == "rebuild"
        end
        if p["place"] == "property"
          pr = props.active? ? props.at(site) : nil
          return "its site is no longer part of the property" unless pr && pr.id == p["property"]
          return "#{p.dig('by', 'name')} may no longer build on #{pr.name}" unless props.still_allowed?(p.dig("by", "id"), p.dig("by", "name"), pr, "remodel")
          return "#{pr.name} has room for no more rooms" if p["rooms_n"].to_i.positive? && pr.rooms.size + p["rooms_n"].to_i > props.max_rooms(pr)
        end
        return authority_refusal(p) if p["kind"] == "upgrade"

        case p["work"]
        when "building", "expansion"
          return "the way #{p['dir']} is taken" if site.exits.key?(p["dir"])
          return "the structure it extends is gone" if p["work"] == "expansion" && !structure(p["host"])

          space = site.area && world.map_space(site.area)
          return "something stands where it would go" if (p["coords"] || {}).values.any? { |xyz| world.room_at(space, xyz) }
        when "barrier"
          ex = site.exits[p["dir"]] or return "the way #{p['dir']} is gone"
          other = world.room(p["target"].to_s) or return "the room beyond it is gone"
          return "the way #{p['dir']} no longer leads to #{other.name}" unless ex.to.to_s == other.id
          return "the way back from #{other.name} has changed" if p["rev"] && other.exits[p["rev"]]&.to.to_s != site.id
        when "link"
          other = world.room(p["target"].to_s) or return "the room it joins is gone"
          return "the way #{p['dir']} is taken" if site.exits.key?(p["dir"])
          return "#{other.name} has a way #{p['rev']} already" if other.exits.key?(p["rev"])
        end
        _ = bp
        authority_refusal(p)
      end

      # -- completion ------------------------------------------------------------------------------

      # Inside the last stage's unit. A project completes exactly once.
      def finish_project!(p)
        raise ValidationError, "#{p['name']} is #{p['status']}." unless p["status"] == "active"

        bp = @defs.blueprint(p["blueprint"])
        st = case p["kind"]
             when "upgrade" then apply_upgrade!(structure(p["structure"]), bp, p)
             when "rebuild" then apply_rebuild!(structure(p["structure"]), p)
             else build_structure!(p, bp)
             end
        return_equipment!(p, p["workers"])
        p["workers"] = []
        p["status"] = "completed"
        p["completed"] = now.round
        p["result"] = st["id"]
        history!(p, "completed", structure: st["id"])
        audit!(:project_completed, by: nil, project: p["id"], structure: st["id"], kind: p["kind"], owner: st["owner"])
        publish(:construction_completed, project: p["id"], structure: st["id"], blueprint: bp.id, kind: p["kind"], owner: st["owner"],
                                         by: p.dig("by", "id"))
        st
      end

      def build_structure!(p, bp)
        site = world.room(p["site"])
        if p["work"] == "expansion"
          host = structure(p["host"])
          guard!(host)
          n = host["ext_seq"].to_i + 1
          host["ext_seq"] = n
          made = make_rooms!(host, bp, site, p["dir"], p["rev"], coords: p["coords"], seq: n)
          (host["expansions"] ||= []) << { "blueprint" => bp.id, "rooms" => made.values.map(&:id), "project" => p["id"], "t" => now.round }
          # (the entrance of an expansion is a way inside the structure, not out of it)
          host["exits"] = Array(host["exits"]).reject { |rid, d| rid == site.id && d == p["dir"] } if Array(host["rooms"]).include?(site.id)
          join_property!(host, made.values)
          history!(host, "expanded", blueprint: bp.id, rooms: made.size)
          index_structure!(host)
          return host
        end
        st = new_structure(p, bp)
        add_record!(@structures, st)
        case p["work"]
        when "building"
          made = make_rooms!(st, bp, site, p["dir"], p["rev"], coords: p["coords"])
          join_property!(st, made.values)
        when "barrier"
          if (door = bp["door"])
            other = world.room(p["target"].to_s)
            [[site, p["dir"], other], [other, p["rev"], site]].each do |r, d, to|
              ex = (d && r&.exits&.[](d)) or next
              next if ex.door? || ex.to.to_s != to&.id.to_s # (never an exit that leads somewhere else)

              guard_room!(r)
              ex.door_name = (door["name"] || "gate").to_s[0, 30]
              ex.set_flag("door")
              ex.set_flag("closed")
              ex.set_flag("locked") if door["locked"]
              st["doors"] << [r.id, d]
              r.area&.room_changed(r)
            end
            st["locked"] = true if door["locked"]
          end
        when "link"
          other = world.room(p["target"])
          guard_room!(site)
          guard_room!(other)
          world.link(site, p["dir"], other)
          world.link(other, p["rev"], site)
          st["exits"] = [[site.id, p["dir"]], [other.id, p["rev"]]]
        end
        Array(bp["fixtures"]).each { |proto| place_fixture!(st, proto, world.room(st["rooms"].first.to_s) || site) }
        index_structure!(st)
        apply_functions!(st, bp)
        init_charges!(st, bp)
        after_commit do
          register_objective!(st)
          function_event(st, "completed", {})
        end
        st
      end

      # Rooms built on a property are part of it (its permissions, storage,
      # furnishing, leases and sale cover them).
      def join_property!(st, rooms)
        p = property_of(st)
        return if p.nil? || rooms.empty?

        props.guard_estate!(p)
        p.st["rooms_add"] = (Array(p.st["rooms_add"]) + rooms.map(&:id)).uniq
        props.dirty!(p)
        props.reindex!
        eco.on_rollback { props.reindex! } if in_unit?
      end

      def quality_for(p)
        q = 100.0
        @defs.hooks[:quality].each do |id, hook|
          v = guarded("construction_quality #{id}") { hook.call(project_view(p), api) }
          q = v.to_f if v.is_a?(Numeric)
        end
        q.clamp(1.0, 100.0).round(1)
      end

      # Maximum durability at a quality (half the design at the worst, all of it at the best).
      def max_for(bp, quality) = [(bp["durability"].to_i * (0.5 + (quality.to_f / 200.0))).round, 1].max

      def new_structure(p, bp)
        q = quality_for(p)
        max = max_for(bp, q)
        { "id" => next_id("s"), "blueprint" => bp.id, "name" => p["name"], "work" => p["work"], "owner" => p["owner"], "co_owners" => [],
          "property" => p["property"], "place" => p["place"], "zone" => p["zone"], "host" => p["host"], "site" => p["site"],
          "dir" => p["dir"], "rev" => p["rev"], "target" => p["target"], "public" => p["public"] ? true : nil, "rooms" => [],
          "room_keys" => {}, "exits" => [], "doors" => [], "fixtures" => [], "quality" => q, "max" => max, "durability" => max,
          "state" => "standing", "built" => now.round, "by" => p["by"], "kv" => 0, "keys" => 0, "active_at" => now.round,
          "charges" => {}, "stock" => {}, "output" => {}, "cost" => p["spent"].dup, "history" => [] }.compact
      end

      # -- cancelling ------------------------------------------------------------------------------

      # Cancels a project: the money of its unfinished stage goes back to
      # whoever paid it, its materials to whoever delivered them (in hand
      # if they are in the game, else waiting for them: `build reclaim`),
      # its equipment to its owners. Finished stages are spent.
      def cancel!(c, p, why = nil)
        manage!(c, p) if c
        live!(p)
        unit(p) do
          refund_stage!(p)
          return_materials!(p)
          return_equipment!(p, p["workers"])
          p["workers"] = []
          p["status"] = "cancelled"
          p["cancelled"] = now.round
          p["why"] = why
          history!(p, "cancelled", by: actor_ref(c), why: why)
          audit!(:project_cancelled, by: c, project: p["id"], why: why)
          publish(:construction_cancelled, project: p["id"], by: c, why: why)
        end
        reindex_projects!
        refresh_site_protocols(p["site"])
        p
      end

      def refund_stage!(p)
        s = current_stage(p) or return
        Array(s["payments"]).each_with_index do |pay, i|
          next unless pay["amount"].to_i.positive?

          eco.pay(from: escrow, to: eco.payee(pay["from"]), cur: s["currency"], amount: pay["amount"].to_i, type: "refund", fee: false,
                  op: "construction:#{p['id']}:#{s['id']}:refund:#{i}", meta: { "for" => "construction_refund", "project" => p["id"] })
          p["spent"][s["currency"]] = [p["spent"][s["currency"]].to_i - pay["amount"].to_i, 0].max
        end
        s["payments"] = []
        s["paid"] = 0
      end

      # Each contributor gets back the count they delivered, from the
      # units in escrow (stacks may have joined there: units are counted).
      def return_materials!(p)
        pool = vault.items(vault_ref(p))
        (p["held"] || {}).each do |cid, mats|
          give = []
          mats.each do |ref, n|
            left = n.to_i
            pool.select { |i| i.world && i.proto_id == ref && vault.held?(i) && vault.ref_of(i) == vault_ref(p) }.each do |i|
              break if left <= 0

              q = Gear::ItemData.qty(i)
              part = q > left ? vault.split(i, left).then { |x| vault.put(x, ref: vault_ref(p), owner: cid) } : i
              give << part
              left -= Gear::ItemData.qty(part)
            end
          end
          vault.deliver("construction", cid, items: give, auto: true, note: "Your materials from #{p['name']}") unless give.empty?
        end
        p["held"] = {}
        (s = current_stage(p)) && (s["delivered"] = {})
      end

      def return_equipment!(p, workers)
        Array(workers).each do |w|
          id = w["item"] or next
          item = world.find(id) or next
          next unless vault.held?(item)

          vault.deliver("construction", w["by"], items: [item], auto: true, note: "Your #{item.name} from #{p['name']}")
        end
      end

      # What waits for a character from cancelled projects.
      def reclaim!(c)
        got = vault.collect!(c) { |place| place == "construction" }
        got.flat_map { |_, items, _| items }
      end

      def tell_project(p, text)
        ids = ([p.dig("by", "id")] + p["contrib"].keys).uniq
        ids.each { |cid| (ch = world.find(cid)).is_a?(Character) && ch.online? && tell(ch, text) }
      end

      def touch_owner!(c, p)
        st = p["structure"] && structure(p["structure"])
        touch_structure!(c, st) if st
      end

      # Projects nobody has touched for too long are cancelled (their
      # holdings go back), so a site is never reserved for ever.
      def idle_projects_tick!
        days = policy("project_idle_days").to_f
        return unless days.positive?

        live_projects.each do |p|
          next if now - p["updated"].to_f < days * 86_400

          guarded("construction idle project #{p['id']}") { cancel!(nil, p, "left idle") }
        end
      end
    end
  end
end
