# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Building vehicles from blueprints (mixed into System).
    #
    # A blueprint names a chassis (a vehicle prototype), the components to
    # install, and one or more stages. A stage is either a crafting recipe
    # (a Gear crafting job: its stations, tools, material reservations,
    # timing and outcome are the Equipment System's) or materials and time.
    #
    # Materials of a stage are reserved when it starts, exactly the units
    # it needs (stacks are split), with the Equipment System's reservations:
    # they can't be dropped, given, sold, worn or used for anything else,
    # and they are consumed only when the stage completes. Cancelling the
    # project (or a material being taken away by the system: a death, staff)
    # gives everything back. A recipe stage is followed by its crafting job's
    # own id, never by recipe (two projects, or a project and an ordinary
    # craft of the same recipe, can't be confused).
    #
    # Components are checked against the chassis before anything starts
    # (slots, sizes, power), and if one still can't be installed at the end
    # it goes to the builder instead of being lost.
    #
    # The project is saved on its builder (craft_data["vproj"]) with the
    # reservations, so a crash can neither lose materials nor build twice:
    # the vehicle appears and the project is marked done in the same save.
    module Construction
      def blueprint(id) = @defs.blueprint(id) || @defs.find(:blueprint, id)

      def projects(actor) = Array(actor.craft_data["vproj"])
      def active_project(actor) = projects(actor).find { |p| !%w[done cancelled].include?(p["state"]) }

      def start_project(actor, blueprint_id)
        bp = blueprint(blueprint_id) or raise ValidationError, "There is no blueprint #{blueprint_id}."
        raise ValidationError, "#{bp.name}: its chassis is missing." unless world.prototype(bp["chassis"].to_s)

        if (why = unmet(actor, nil, bp["requires"]))
          raise ValidationError, "You can't build #{bp.name}: it needs #{why}."
        end
        raise ValidationError, "You can't build that here: you need #{Appearance::Grammar.with_article(bp['station'].to_s.tr('_', ' '))}." if bp["station"] && !station_here?(actor, bp["station"])
        raise ValidationError, "You are already building something ('construct cancel' to stop)." if active_project(actor)
        if (why = blueprint_problem(bp))
          raise ValidationError, "#{bp.name} can't be built as designed: #{why}."
        end

        proj = { "id" => YamiMUD::ID.generate("vp"), "bp" => bp.id, "stage" => 0, "room" => actor.room&.id,
                 "started" => wall_now.round, "state" => "ready" }
        list = (actor.craft_data["vproj"] ||= [])
        list.reject! { |p| %w[done cancelled].include?(p["state"]) }
        list << proj
        dirty(actor)
        publish(:construction_started, actor: actor, blueprint: bp.id, project: proj["id"])
        begin
          advance(actor, proj)
        rescue ValidationError
          list.delete(proj) # nothing was reserved or spent: as if never started
          dirty(actor)
          raise
        end
        proj
      end

      # Whether every component of a blueprint fits its chassis (slots,
      # sizes): the designer's own checks, from data. (Power and heat are
      # the owner's to balance later, as with any vehicle.)
      def blueprint_problem(bp)
        comps = bp["components"] || {}
        return nil if comps.empty?

        pv = preview(bp["chassis"].to_s, components: comps)
        bad = Array(pv["problems"]).find { |p| p.match?(/ at [a-z0-9_]+: |no such item/) }
        bad
      rescue ValidationError => e
        e.message
      end

      def station_here?(actor, type)
        return true unless gear.enabled?

        gear.stations_near(actor).any? { |s| gear.station_data(s)&.[]("type") == type.to_s }
      end

      def stages_of(bp)
        list = Array(bp["stages"])
        list.empty? ? [{ "name" => "Assembly", "seconds" => 0 }] : list
      end

      # Runs the project's current stage (or finishes the project).
      def advance(actor, proj)
        bp = blueprint(proj["bp"]) or return fail_project(actor, proj, "its blueprint is gone")
        stages = stages_of(bp)
        i = proj["stage"].to_i
        return finish_project(actor, proj, bp) if i >= stages.size

        st = stages[i]
        label = "#{bp.name}, #{st['name'] || "stage #{i + 1}"}"
        if st["recipe"]
          job = begin
            gear.craft(actor, st["recipe"])
          rescue ValidationError => e
            raise ValidationError, "#{label}: #{e.message}"
          end
          proj["state"] = "crafting"
          proj["job"] = job["id"]
          dirty(actor)
          # A craft with no duration is done already (its event came before
          # the project knew the job's id).
          crafted(actor: actor, job: job["id"], outcome: job.dig("result", "outcome"), items: Array(job.dig("result", "items"))) if job["result"]
          return proj
        end
        reserve_stage!(actor, proj, st["materials"] || {}, label)
        secs = st["seconds"].to_f
        proj["state"] = "working"
        proj["until"] = (wall_now + secs).round(2)
        dirty(actor)
        actor.send_text("You work on #{label} (#{secs.round}s).") if actor.is_a?(Character) && secs.positive?
        schedule_stage(actor, proj, secs)
        proj
      end

      # Materials of a stage: item prototype id => units, reserved all at
      # once or not at all.
      def reserve_stage!(actor, proj, mats, label)
        return if mats.empty?

        rid = "#{proj['id']}s#{proj['stage'].to_i}"
        plan = mats.map do |ref, n|
          have = actor.items.select { |i| i.proto_id == ref && !Gear::ItemData.worn?(i) && !Gear::ItemData.reserved(i) }
          total = have.sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "#{label} needs #{n} x #{world.prototype(ref)&.name || ref} (you have #{total})." if total < n

          [have, n.to_i]
        end
        reserved = []
        begin
          plan.each do |items, n|
            left = n
            items.each do |i|
              break if left <= 0

              take = [Gear::ItemData.qty(i), left].min
              reserved << gear.reserve_units(i, take, rid)
              left -= take
            end
          end
        rescue ValidationError
          gear.release_reserved(actor, rid, reserved.map(&:id))
          raise
        end
        proj["rsv"] = rid
        proj["items"] = reserved.map(&:id)
        gear.inventory_changed(actor)
      end

      # One timer per project (resuming twice, at start and at login or after
      # a copyover, doesn't schedule the stage twice).
      def schedule_stage(actor, proj, secs)
        @stage_tasks ||= {}
        @stage_tasks.delete(proj["id"])&.cancel!
        @stage_tasks[proj["id"]] = @engine.scheduler.after([secs, 0.0].max, owner: actor, name: "vehicle stage #{proj['id']}") do
          @stage_tasks.delete(proj["id"])
          stage_done(actor, proj["id"]) if actor.world
        end
      end

      def find_project(actor, id) = projects(actor).find { |p| p["id"] == id }

      def stage_done(actor, proj_id)
        proj = find_project(actor, proj_id) or return
        return unless proj["state"] == "working"
        return if proj["until"].to_f > wall_now + 0.05

        # The reserved materials go into the vehicle now; if any is gone,
        # the stage didn't happen (the rest is given back).
        if (rid = proj["rsv"])
          items = Array(proj["items"]).map { |id| world.find(id.to_s) }
          if items.any? { |i| i.nil? || Gear::ItemData.reserved(i) != rid || !gear.carrier_of(i).equal?(actor) }
            gear.release_reserved(actor, rid, Array(proj["items"]))
            proj.delete("rsv")
            proj.delete("items")
            proj["state"] = "ready"
            dirty(actor)
            actor.send_text("{yellow}Materials for your construction are missing; gather them and 'construct continue'.{x}") if actor.is_a?(Character)
            return
          end
          items.each { |i| world.destroy(i) }
          proj.delete("rsv")
          proj.delete("items")
          gear.inventory_changed(actor)
        end
        next_stage(actor, proj)
      end

      def next_stage(actor, proj)
        proj["stage"] = proj["stage"].to_i + 1
        proj["state"] = "ready"
        %w[until job].each { |k| proj.delete(k) }
        dirty(actor)
        publish(:construction_stage, actor: actor, project: proj["id"], stage: proj["stage"])
        begin
          advance(actor, proj)
        rescue ValidationError => e
          actor.send_text("{yellow}#{e.message} (use 'construct continue' when you are ready){x}") if actor.is_a?(Character)
        end
      end

      # Gear's item_crafted: the project whose stage is this very job.
      def crafted(e)
        actor = e[:actor] or return
        proj = projects(actor).find { |p| p["state"] == "crafting" && p["job"] && p["job"] == e[:job] } or return
        if e[:outcome] == "failure"
          # A failed craft doesn't complete the stage: it waits to be tried again.
          proj["state"] = "ready"
          proj.delete("job")
          dirty(actor)
          actor.send_text("{yellow}That stage didn't come out; 'construct continue' to try again.{x}") if actor.is_a?(Character)
          return
        end
        finish_craft_stage(actor, proj, Array(e[:items]))
      end

      def finish_craft_stage(actor, proj, items)
        return unless proj["state"] == "crafting"

        items.each do |i|
          i = world.find(i.to_s) unless i.is_a?(Entity)
          world.destroy(i) if i&.world # the stage's work goes into the vehicle
        end
        next_stage(actor, proj)
      end

      # Gear's craft_cancelled: that stage has to be done again.
      def craft_cancelled(e)
        actor = e[:actor] or return
        proj = projects(actor).find { |p| p["state"] == "crafting" && p["job"] == e[:job] } or return
        proj["state"] = "ready"
        proj.delete("job")
        dirty(actor)
      end

      def cancel_project(actor, reason: "cancelled")
        proj = active_project(actor) or raise ValidationError, "You aren't building anything."
        if (rid = proj["rsv"])
          gear.release_reserved(actor, rid, Array(proj["items"]))
        end
        if proj["state"] == "crafting" && proj["job"] && gear.find_job(actor, proj["job"])
          proj["state"] = "cancelled" # (so craft_cancelled finds nothing to reset)
          gear.cancel_job(actor, proj["job"], reason: reason)
        end
        proj["state"] = "cancelled"
        %w[rsv items until job].each { |k| proj.delete(k) }
        dirty(actor)
        bp = blueprint(proj["bp"])
        actor.send_text("You stop building #{bp&.name || 'the vehicle'} (#{reason}); your materials are returned.") if actor.is_a?(Character)
        publish(:construction_cancelled, actor: actor, project: proj["id"], reason: reason)
        proj
      end

      def finish_project(actor, proj, bp)
        room = world.room(proj["room"].to_s) || actor.room
        v = world.spawn(bp["chassis"], into: room, spawned_by: "construction")
        prepare(v)
        left_over = []
        (bp["components"] || {}).each do |slot, ref|
          item = world.spawn(ref, into: v)
          # A blueprint is built as designed (like a prototype's own
          # equipment, a part may need power the owner adds later): only a
          # part that doesn't physically fit is left out.
          why = part_fit_problem(v, item, at: slot)
          if why.nil?
            begin
              gear.equip(v, item, at: slot, force: true)
              next
            rescue ValidationError => e
              why = e.message
            end
          end
          # Not installed: the builder gets the part rather than losing it.
          Log.warn("blueprint #{bp.id}: #{ref} at #{slot}: #{why}")
          gear.enabled? && Gear.holder?(actor) && actor.world ? item.move_to(actor) : item.move_to(room)
          left_over << [item, slot, why]
        end
        set_owner(v, actor, by: actor)
        history!(v, actor, "built from blueprint #{bp.id}")
        proj["state"] = "done"
        proj["vehicle"] = v.id
        proj["uninstalled"] = left_over.map { |i, s, _| { "item" => i.id, "slot" => s } } unless left_over.empty?
        dirty(actor)
        components_changed(v)
        gear.inventory_changed(actor) if gear.enabled? && !left_over.empty?
        if actor.is_a?(Character)
          actor.send_text("{bgreen}#{v.name} is finished!{x}")
          left_over.each { |i, s, why| actor.send_text("{yellow}#{i.name} couldn't be fitted at #{s} (#{why}); you keep it.{x}") }
        end
        publish(:constructed, actor: actor, vehicle: v, blueprint: bp.id, uninstalled: left_over.map(&:first))
        v
      end

      def fail_project(actor, proj, why)
        gear.release_reserved(actor, proj["rsv"], Array(proj["items"])) if proj["rsv"]
        proj["state"] = "done"
        proj["failed"] = why
        dirty(actor)
        nil
      end

      # After a restart or login: timed stages continue; a recipe stage
      # whose job finished meanwhile moves on.
      def resume_projects(actor)
        projects(actor).each do |p|
          case p["state"]
          when "working" then schedule_stage(actor, p, p["until"].to_f - wall_now)
          when "crafting"
            next if p["job"] && gear.find_job(actor, p["job"])

            if p["job"] && Array(actor.craft_data["done"]).include?(p["job"])
              next_stage(actor, p)
            else
              p["state"] = "ready"
              p.delete("job")
              dirty(actor)
            end
          end
        end
      end

      def continue_project(actor)
        proj = active_project(actor) or raise ValidationError, "You have nothing waiting to be built."
        raise ValidationError, "That stage is still under way." unless proj["state"] == "ready"

        advance(actor, proj)
      end

      # The reservation owner registered with the Equipment System.
      def construction_reservation_live?(actor, id)
        actor.respond_to?(:craft_data) && projects(actor).any? { |p| p["rsv"] == id && p["state"] == "working" }
      end
    end
  end
end
