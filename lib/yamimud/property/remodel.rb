# frozen_string_literal: true

module YamiMUD
  module Property
    # Remodelling and advancement (mixed into Property::System). Docs:
    # docs/PROPERTY.md#remodelling.
    #
    # A property type lists the remodel templates its owners may use:
    # renaming and describing rooms, adding an extension (a new room, in
    # the property's own area, joined to the room where it is ordered),
    # removing one, connecting two of its rooms, making a way a door,
    # setting a room's environment (lighting, indoors, temperature...), and
    # more storage or furnishing room. Each has a cost, materials,
    # requirements, a time to complete and, unless the template says
    # otherwise, needs the territory's construction policy. A job is paid
    # and its materials used when ordered; the sweep completes it (no timer
    # per job), checking again that it can be done; if it can't, it is
    # recorded as failed and nothing in the world changes.
    #
    # Nothing a remodel does can leave a room unreachable, an exit leading
    # nowhere, a change outside the property, or an item lost: a room taken
    # away gives its contents (and anyone in it) to the room it joined.
    #
    # Tiers: a type's tiers in rank order; upgrading to the next is a job
    # too. A tier adds rooms, storage, furnishing, occupancy, security,
    # access methods and facilities (room flags), and multiplies the
    # property's value.
    module Remodel
      def current_tier(p) = @defs.tier(p.tier_id)

      def tier_bonus(p, what)
        key = what == "max_rooms" ? "rooms" : what
        current_tier(p)&.[](key).to_i
      end

      def max_rooms(p) = (p.defn["max_rooms"] || p.type["max_rooms"]).to_i + tier_bonus(p, "max_rooms")

      def next_tier(p)
        list = @defs.tiers_for(p.type)
        cur = current_tier(p)
        cur ? list.find { |t| t["rank"].to_i > cur["rank"].to_i } : list.first
      end

      def remodels_for(p) = Array(p.type["remodels"]).filter_map { |id| @defs.get(:remodel, id) }

      def find_remodel(p, word)
        w = word.to_s.downcase.tr(" ", "_")
        remodels_for(p).find { |t| t.id == w || t["action"] == w || t.name.downcase.tr(" ", "_") == w }
      end

      # Checks what a job needs (requirements, materials, money) without
      # changing anything: [amount, currency].
      def job_cost!(c, p, spec, what)
        (spec["requires"] || nil).then do |req|
          ok, why = Gear::Conditions.check(@engine, c, req)
          raise ValidationError, "You can't #{what}: #{why}." unless ok
        end
        (spec["materials"] || {}).each do |ref, n|
          have = free_materials(c, ref).sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "You need #{n.to_i} x #{world.prototype(ref)&.name || ref}." if have < n.to_i
        end
        amount = (spec.dig("cost", "amount") || 0).to_f.ceil
        cur = currency(p, spec.dig("cost", "currency"))
        raise ValidationError, "You need #{money(cur, amount)}." if amount.positive? && !can_pay?(c, cur, amount)

        [amount, cur]
      end

      # Materials a character can put to work: carried, not worn, not
      # reserved for anything else (a job, a sale, crafting).
      def free_materials(c, ref)
        c.items.select { |i| i.proto_id == ref && !Gear::ItemData.reserved(i) && !Gear::ItemData.worn?(i) }
      end

      def vault = eco.vault
      def job_ref(p, job) = "property-#{p.id}-#{job['id']}-#{job['t']}"

      # Reserves the very units a job needs: split off their stacks and
      # put in the economy's escrow (the vault), inside the unit. Reserved
      # units are nobody else's to use, so two jobs (in one unit or not)
      # can never spend the same materials; if the unit fails, the vault
      # puts them back where they were.
      def reserve_materials!(c, p, job, mats)
        ids = []
        mats.each do |ref, n|
          left = n
          free_materials(c, ref).each do |i|
            break if left <= 0

            q = Gear::ItemData.qty(i)
            part = q > left ? @engine.gear.split_stack(i, left) : i
            vault.put(part, ref: job_ref(p, job), owner: c.id, note: "materials for work on #{p.name}")
            ids << part.id
            left -= Gear::ItemData.qty(part)
          end
          raise ValidationError, "You need #{n} x #{world.prototype(ref)&.name || ref}." if left.positive?
        end
        job["reserved"] = ids
      end

      # The work is done: the reserved units are used up (released inside
      # the unit, so a failure puts them back in escrow; destroyed once it
      # has committed).
      def use_reserved!(job)
        Array(job["reserved"]).each do |id|
          i = world.find(id) or next
          next unless vault.held?(i)

          vault.release(i, vault.room)
          eco.after_commit { world.destroy(i) if i.world && !vault.held?(i) }
        end
      end

      # Pays for a job (inside a unit): the money is held in escrow until
      # the work is done (then it goes where the template says) or can't be
      # (then it goes back); the materials are reserved in the vault the
      # same way.
      def pay_job!(c, p, spec, what, job)
        amount, cur = job_cost!(c, p, spec, what)
        if amount.positive?
          eco.pay(from: c, to: escrow, cur: cur, amount: amount, type: "payment", fee: false, op: "#{job_op(p, job)}:paid",
                  meta: { "for" => "property_#{what}", "property" => p.id })
          statement!(p, what, amount, cur, by: c.id)
        end
        job["paid"] = { "amount" => amount, "currency" => cur, "from" => c.id, "to" => spec.dig("cost", "to") }
        used = (spec["materials"] || {}).to_h { |ref, n| [ref.to_s, n.to_i] }.select { |_, n| n.positive? }
        unless used.empty?
          job["materials"] = used
          reserve_materials!(c, p, job, used)
        end
        amount
      end

      def job_op(p, job) = "property:#{p.id}:job:#{job['id']}:#{job['t']}"

      def new_job(c, p, kind, **info)
        op_id(p, "job") # (each job its own number, so its money's operation ids are its own)
        { "id" => "j#{p.st['ops'].to_i}", "t" => now.round, "kind" => kind, "by" => c.id, "bn" => c.name }.merge(info.transform_keys(&:to_s))
      end

      # Orders a remodel: checked, paid, then done now or by the sweep.
      def remodel!(c, p, template, room: c.room, args: {})
        active!
        t = find_remodel(p, template) or raise ValidationError, "#{p.name} can't be remodelled like that (#{remodels_for(p).map(&:id).join(', ')})."
        raise ValidationError, "Stand in #{p.name} to remodel it." unless room && at(room).equal?(p)

        require!(c, p, "remodel")
        if t["permit"] != false && (why = outer_refusal(c, room, "construction"))
          raise ValidationError, why
        end
        job = new_job(c, p, "remodel", template: t.id, room: room.id, args: args.transform_keys(&:to_s))
        check_remodel!(p, t, job)
        job_cost!(c, p, t.data, "remodel")
        ev = publish(:before_property_remodel, property: p.id, character: c, template: t.id, room: room.id, args: job["args"])
        raise ValidationError, (ev.cancel_reason || "You can't remodel now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        unit(p) do
          pay_job!(c, p, t.data, "remodel", job)
          queue_job!(p, job, t["seconds"].to_f)
        end
      end

      def upgrade!(c, p)
        active!
        t = next_tier(p) or raise ValidationError, "#{p.name} is as grand as #{Appearance::Grammar.with_article(p.type.name.downcase)} gets."
        raise ValidationError, "Only its owners improve #{p.name}." unless majority?(c, p) || staff?(c)
        if (why = (r = first_room(p)) && outer_refusal(c, r, "construction"))
          raise ValidationError, why
        end
        raise ValidationError, "#{p.name} is being worked on already." if Array(p.st["jobs"]).any? { |j| j["kind"] == "tier" }

        job = new_job(c, p, "tier", tier: t.id)
        job_cost!(c, p, t.data, "upgrade")
        unit(p) do
          pay_job!(c, p, t.data, "upgrade", job)
          queue_job!(p, job, t["seconds"].to_f)
        end
      end

      def queue_job!(p, job, secs)
        if secs.positive?
          job["ends"] = (now + secs).round
          (p.st["jobs"] ||= []) << job
          history!(p, "work_ordered", by: "c:#{job['by']}", job: job["template"] || job["tier"], ends: job["ends"])
          dirty!(p)
          return job
        end
        complete_job!(p, job, immediate: true)
        job
      end

      def settle_jobs!(p, at = now)
        jobs = p.st["jobs"] or return
        due = jobs.select { |j| j["ends"].to_f <= at }
        return if due.empty?

        due.each { |j| complete_job!(p, j) }
      end

      # Why a job ordered earlier can't be done now (nil: it can). Whoever
      # ordered it must still have the authority (online, or as saved), the
      # territory's construction policy must still allow it, and the work
      # must still fit the property.
      def job_refusal(p, job)
        c = character_for(job["by"], job["bn"]) or return "whoever ordered it is gone"
        if job["kind"] == "tier"
          return "#{c.name} may no longer improve #{p.name}" unless majority?(c, p) || staff?(c)

          t = @defs.tier(job["tier"]) or return "that tier is gone"
          cur = current_tier(p)
          return "#{p.name} is #{cur.name} already" if cur && cur["rank"].to_i >= t["rank"].to_i
          return (r = first_room(p)) && outer_refusal(c, r, "construction")
        end
        return "#{c.name} may no longer remodel #{p.name}" unless allowed?(c, p, "remodel")

        t = @defs.get(:remodel, job["template"]) or return "the plan is gone"
        room = job_room(p, job)
        return outer_refusal(c, room, "construction") if t["permit"] != false

        nil
      rescue ValidationError => e
        e.message
      end

      # Completes a job, or (if it can no longer be done) cancels it: the
      # money held for it back to whoever paid, the materials back to them
      # (into their hands, or held for them in the property while they are
      # offline). Either way in one unit. A job done at once (no time to
      # wait) that can't be done is refused instead, and nothing is paid.
      def complete_job!(p, job, immediate: false)
        unit(p) do
          (p.st["jobs"] || []).delete_if { |j| j["id"] == job["id"] && j["t"] == job["t"] }
          p.st.delete("jobs") if p.st["jobs"]&.empty?
          if (why = job_refusal(p, job))
            raise ValidationError, why if immediate

            cancel_job!(p, job, why)
          else
            do_job!(p, job)
          end
          dirty!(p)
        end
      rescue ValidationError => e
        raise if immediate

        # (the work itself failed part-way: the unit put everything back, the job included; cancel it on its own)
        unit(p) do
          (p.st["jobs"] || []).delete_if { |j| j["id"] == job["id"] && j["t"] == job["t"] }
          p.st.delete("jobs") if p.st["jobs"]&.empty?
          cancel_job!(p, job, e.message)
          dirty!(p)
        end
        false
      end

      # The money held for a job goes where its template says.
      def pay_out_job!(p, job)
        paid = job["paid"] or return
        amount = paid["amount"].to_i
        return unless amount.positive?

        to = destination(p, paid["to"])
        op = "#{job_op(p, job)}:done"
        to ? eco.pay(from: escrow, to: to, cur: paid["currency"], amount: amount, type: "payment", fee: false, op: op, meta: { "for" => "property_work", "property" => p.id })
           : eco.destroy(from: escrow, cur: paid["currency"], amount: amount, sink: "property_work", op: op, meta: { "property" => p.id })
      end

      def cancel_job!(p, job, why)
        refunded = 0
        if (paid = job["paid"]) && paid["amount"].to_i.positive?
          refunded = paid["amount"].to_i
          eco.pay(from: escrow, to: payee_of("c:#{paid['from']}"), cur: paid["currency"], amount: refunded, type: "payment", fee: false,
                  op: "#{job_op(p, job)}:refund", meta: { "for" => "property_work_refund", "property" => p.id })
          statement!(p, "work_refunded", -refunded, paid["currency"], to: paid["from"])
        end
        return_materials!(p, job)
        history!(p, "work_failed", by: "c:#{job['by']}", job: job["template"] || job["tier"], why: why, refunded: refunded)
        publish(:property_remodel_failed, property: p.id, template: job["template"] || job["tier"], why: why, refunded: refunded)
      end

      # The materials of work that won't be done go back to whoever ordered
      # it: the very units reserved for it, out of escrow (into their hands,
      # or held for them in the property while they are offline). Work
      # ordered before materials were reserved had them used up at once:
      # those are made again, and unmade if the unit fails. Nothing is
      # given back twice: a unit that fails puts the units back in escrow.
      def return_materials!(p, job)
        who = world.find(job["by"].to_s)
        who = nil unless who.is_a?(Character)
        spot = who ? nil : first_room(p)
        if job.key?("reserved")
          Array(job["reserved"]).each do |id|
            i = world.find(id) or next
            next unless vault.held?(i) && (who || spot)

            vault.release(i, who || spot)
            hold_for!(p, i, job["by"]) unless who
          end
          return
        end
        (job["materials"] || {}).each do |ref, n|
          next unless world.prototype(ref) && (who || spot)

          n.to_i.times do
            i = world.spawn(ref, into: who || spot, spawned_by: "property_refund")
            next unless i

            eco.on_rollback { world.destroy(i) if i.world } if in_unit? # (a refund that didn't happen makes nothing)
            hold_for!(p, i, job["by"]) unless who
          end
        end
      end

      def hold_for!(p, item, who)
        guard_item!(item)
        item["p_dep"] = who
        item["p_hold"] = who
        ((@global["held"][who] ||= []) << [p.id, item.id]).uniq!
        dirty_global!
      end

      def do_job!(p, job)
        pay_out_job!(p, job)
        use_reserved!(job)
        if job["kind"] == "tier"
          before = p.tier_id
          p.st["tier"] = job["tier"]
          live_rooms(p).each do |r|
            guard_room!(r)
            apply_flags!(p, r)
          end
          history!(p, "upgraded", by: "c:#{job['by']}", from: before, to: job["tier"])
          publish(:property_upgraded, property: p.id, from: before, to: job["tier"], by: job["by"])
          return true
        end
        t = @defs.get(:remodel, job["template"]) or raise ValidationError, "the plan is gone"
        check_remodel!(p, t, job)
        apply_remodel!(p, t, job)
        history!(p, "remodeled", by: "c:#{job['by']}", template: t.id, room: job["room"], args: job["args"].empty? ? nil : job["args"])
        publish(:property_remodeled, property: p.id, template: t.id, action: t["action"], room: job["room"], by: job["by"])
        publish(:property_expanded, property: p.id, room: job["new_room"], by: job["by"]) if t["action"] == "extension"
        true
      end

      def job_room(p, job)
        r = world.room(job["room"].to_s) or raise ValidationError, "that room is gone"
        raise ValidationError, "#{r.name} is no longer part of #{p.name}" unless at(r).equal?(p)

        r
      end

      def free_direction!(room, dir)
        dir = Directions.normalize(dir.to_s)
        raise ValidationError, "Which way? (a direction)" unless dir && Directions.valid_name?(dir)
        raise ValidationError, "#{room.name} already has a way #{dir}." if room.exits.key?(dir)

        dir
      end

      # Everything that must hold for a remodel (ordering and completing).
      def check_remodel!(p, t, job)
        room = job_room(p, job)
        a = job["args"]
        case t["action"]
        when "rename" then raise ValidationError, "Name it (2-60 characters)." unless a["name"].to_s.strip.length.between?(2, 60)
        when "describe" then raise ValidationError, "Describe it (10-2000 characters)." unless a["text"].to_s.strip.length.between?(10, 2000)
        when "extension"
          raise ValidationError, "#{p.name} has as many rooms as it may (#{max_rooms(p)})." if p.rooms.size >= max_rooms(p)

          dir = free_direction!(room, a["dir"])
          rev = Directions.reverse(dir) or raise ValidationError, "An extension needs a way back: use a compass direction, up or down."
          a["dir"] = dir
          a["rev"] = rev
        when "remove_extension"
          raise ValidationError, "#{room.name} wasn't added to #{p.name}." unless Array(p.st["rooms_add"]).include?(room.id)

          joined = room_after_removal(p, room)
          raise ValidationError, "Taking #{room.name} away would cut off other rooms." unless joined
        when "connect"
          dir = free_direction!(room, a["dir"])
          other = world.room(a["to"].to_s) || world.room("#{room.id.split(':').first}:#{a['to']}")
          raise ValidationError, "Connect it to another room of #{p.name}." unless other && at(other).equal?(p) && !other.equal?(room)

          rev = Directions.reverse(dir) or raise ValidationError, "Use a direction with a way back."
          raise ValidationError, "#{other.name} already has a way #{rev}." if other.exits.key?(rev)

          a["dir"] = dir
          a["rev"] = rev
          a["to"] = other.id
        when "door"
          dir = Directions.normalize(a["dir"].to_s)
          ex = room.exits[dir] or raise ValidationError, "There is no way #{a['dir']} here."
          raise ValidationError, "There is a door there already." if ex.door?
          raise ValidationError, "That way leads out of #{p.name}: its entrances are the builders'." unless at(world.room(ex.to.to_s)).equal?(p) || entrance?(p, room, dir)

          a["dir"] = dir
        when "environment"
          (t["attrs"] || {}).each { |k, v| Attributes.check(k, v) }
        when "storage", "furnishing" then raise ValidationError, "the template adds nothing" unless t["amount"].to_i.positive?
        end
        true
      end

      def entrance?(p, room, dir) = Array(p["entrances"]).include?("#{room.id}:#{dir}")

      # The property room an extension joins (where its contents go), if
      # taking it away leaves every other room reachable from outside.
      def room_after_removal(p, room)
        rest = p.rooms - [room.id]
        joined = room.exits.values.map { |e| e.to.to_s }.find { |id| rest.include?(id) }
        return nil unless joined

        outside = borders(p).reject { |r, _, _| r.equal?(room) }.map { |r, _, _| r.id }
        seen = Set.new(outside)
        queue = outside.dup
        until queue.empty?
          r = world.room(queue.shift) or next
          r.exits.each_value do |e|
            to = e.to.to_s
            next if to == room.id || !rest.include?(to) || seen.include?(to)

            seen << to
            queue << to
          end
        end
        rest.all? { |id| seen.include?(id) } ? world.room(joined) : nil
      end

      def apply_remodel!(p, t, job)
        room = job_room(p, job)
        a = job["args"]
        guard_room!(room)
        (o = a["to"] && world.room(a["to"].to_s)) && guard_room!(o)
        case t["action"]
        when "rename"
          room.name = a["name"].to_s.strip
          room.area&.room_changed(room)
        when "describe"
          room.description = a["text"].to_s.strip
          room.area&.room_changed(room)
        when "environment"
          (t["attrs"] || {}).each { |k, v| room.set_attr(k, v) }
          room.area&.room_changed(room)
        when "storage", "furnishing"
          p.st["#{t['action']}_bonus"] = p.st["#{t['action']}_bonus"].to_i + t["amount"].to_i
        when "extension"
          area = room.area
          n = p.st["ext_seq"].to_i + 1
          n += 1 while world.room(area.room_ref("#{p.id}_x#{n}"))
          p.st["ext_seq"] = n
          new_room = world.create_room(area, "#{p.id}_x#{n}", (a["name"] || t["room_name"] || "An added room").to_s.strip,
                                       description: (t["room_description"] || "").to_s)
          eco.on_rollback { world.room(new_room.id) && world.remove_room(area, new_room, room) } if in_unit?
          (t["attrs"] || {}).each { |k, v| new_room.set_attr(k, v) }
          world.link(room, a["dir"], new_room)
          world.link(new_room, a["rev"], room)
          (p.st["rooms_add"] ||= []) << new_room.id
          (p.st["ext"] ||= {})[new_room.id] = t.id
          job["new_room"] = new_room.id
          reindex!
        when "remove_extension"
          joined = room_after_removal(p, room) or raise ValidationError, "Taking #{room.name} away would cut off other rooms."
          furniture(p).select { |_, f| f["room"] == room.id }.each_value { |f| f["room"] = joined.id }
          (p.st["flags_added"] || {}).delete(room.id)
          remove_room!(room, joined)
          p.st["rooms_add"].delete(room.id)
          (p.st["ext"] || {}).delete(room.id)
          reindex!
          apply_flags!(p, joined)
        when "connect"
          other = world.room(a["to"])
          world.link(room, a["dir"], other)
          world.link(other, a["rev"], room)
        when "door"
          ex = room.exits[a["dir"]]
          (b = world.room(ex.to.to_s)) && guard_room!(b)
          ex.door_name ||= "door"
          ex.set_flag("door")
          if (back = world.reverse_exit(room, ex))
            back.door_name ||= "door"
            back.set_flag("door")
            (b = world.room(ex.to.to_s)) && b.area&.room_changed(b)
          end
          room.area&.room_changed(room)
        end
      end
    end
  end
end
