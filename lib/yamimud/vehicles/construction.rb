# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Building vehicles from blueprints (mixed into System).
    #
    # A blueprint names a chassis (a vehicle prototype), the components to
    # install, and one or more stages. A stage is either a crafting recipe
    # (a Gear crafting job: its stations, tools, material reservations,
    # timing and outcome are the Equipment System's) or materials and time
    # (the materials are taken when the stage starts, all or none). With
    # one recipe stage a vehicle is a single craft; with several it is
    # assembled step by step.
    #
    # The project is saved on its builder (craft_data["vproj"]) and goes
    # through its stages once each; the vehicle appears, owned by the
    # builder, when the last stage completes, and the project is marked
    # done in the same save, so a crash can neither lose a finished
    # vehicle and keep its project nor build it twice.
    module Construction
      def blueprint(id) = @defs.blueprint(id) || @defs.find(:blueprint, id)

      def projects(actor) = Array(actor.craft_data["vproj"])

      def start_project(actor, blueprint_id)
        bp = blueprint(blueprint_id) or raise ValidationError, "There is no blueprint #{blueprint_id}."
        raise ValidationError, "#{bp.name}: its chassis is missing." unless world.prototype(bp["chassis"].to_s)

        if (why = unmet(actor, nil, bp["requires"]))
          raise ValidationError, "You can't build #{bp.name}: it needs #{why}."
        end
        raise ValidationError, "You can't build that here: you need a #{bp['station']}." if bp["station"] && !station_here?(actor, bp["station"])
        raise ValidationError, "You are already building something." if projects(actor).any? { |p| p["state"] != "done" }

        proj = { "id" => YamiMUD::ID.generate("vp"), "bp" => bp.id, "stage" => 0, "room" => actor.room&.id,
                 "started" => wall_now.round, "state" => "ready" }
        (actor.craft_data["vproj"] ||= []) << proj
        actor.craft_data["vproj"].reject! { |p| p["state"] == "done" && p["id"] != proj["id"] }
        dirty(actor)
        publish(:construction_started, actor: actor, blueprint: bp.id, project: proj["id"])
        advance(actor, proj)
        proj
      end

      def station_here?(actor, type)
        return true unless gear.enabled?

        gear.stations_near(actor).any? { |s| gear.station_data(s)&.[]("type") == type.to_s }
      end

      # Runs the project's current stage (or finishes the project).
      def advance(actor, proj)
        bp = blueprint(proj["bp"]) or return fail_project(actor, proj, "its blueprint is gone")
        stages = Array(bp["stages"])
        stages = [{ "name" => "Assembly", "seconds" => 0 }] if stages.empty?
        i = proj["stage"].to_i
        return finish_project(actor, proj, bp) if i >= stages.size

        st = stages[i]
        if st["recipe"]
          proj["state"] = "crafting"
          proj["recipe"] = st["recipe"]
          dirty(actor)
          begin
            gear.craft(actor, st["recipe"])
          rescue ValidationError => e
            proj["state"] = "ready"
            dirty(actor)
            raise ValidationError, "#{bp.name}, #{st['name'] || "stage #{i + 1}"}: #{e.message}"
          end
          return proj
        end
        take_materials!(actor, st["materials"] || {}, bp.name)
        secs = st["seconds"].to_f
        proj["state"] = "working"
        proj["until"] = (wall_now + secs).round(2)
        dirty(actor)
        actor.send_text("You work on #{bp.name}: #{st['name'] || "stage #{i + 1}"} (#{secs.round}s).") if actor.is_a?(Character) && secs.positive?
        schedule_stage(actor, proj, secs)
        proj
      end

      def schedule_stage(actor, proj, secs)
        @engine.scheduler.after([secs, 0.0].max, owner: actor, name: "vehicle stage #{proj['id']}") do
          stage_done(actor, proj["id"]) if actor.world
        end
      end

      def stage_done(actor, proj_id)
        proj = projects(actor).find { |p| p["id"] == proj_id } or return
        return unless %w[working crafting].include?(proj["state"])
        return if proj["state"] == "working" && proj["until"].to_f > wall_now + 0.05

        proj["stage"] = proj["stage"].to_i + 1
        proj["state"] = "ready"
        proj.delete("until")
        proj.delete("recipe")
        dirty(actor)
        publish(:construction_stage, actor: actor, project: proj_id, stage: proj["stage"])
        begin
          advance(actor, proj)
        rescue ValidationError => e
          actor.send_text("{yellow}#{e.message} (use 'construct continue' when you are ready){x}") if actor.is_a?(Character)
        end
      end

      # A crafting job of a recipe stage finished (Gear's item_crafted).
      def crafted(e)
        actor = e[:actor] or return
        proj = projects(actor).find { |p| p["state"] == "crafting" && p["recipe"] == e[:recipe] } or return
        Array(e[:items]).each { |i| world.destroy(i) if i.world } # the stage's work goes into the vehicle
        stage_done(actor, proj["id"])
      end

      # Materials of a stage: item prototype id => count, taken all at once.
      def take_materials!(actor, mats, name)
        return if mats.empty?

        plan = mats.map do |ref, n|
          have = actor.items.select { |i| i.proto_id == ref && !Gear::ItemData.worn?(i) }
          total = have.sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "#{name} needs #{n} x #{world.prototype(ref)&.name || ref} (you have #{total})." if total < n

          [have, n]
        end
        plan.each do |items, n|
          left = n
          items.each do |i|
            break if left <= 0

            q = Gear::ItemData.qty(i)
            if q <= left
              world.destroy(i)
              left -= q
            else
              gear.change_item(i) { |g| g["n"] = q - left }
              left = 0
            end
          end
        end
        gear.inventory_changed(actor) if gear.enabled?
      end

      def finish_project(actor, proj, bp)
        room = world.room(proj["room"].to_s) || actor.room
        v = world.spawn(bp["chassis"], into: room, spawned_by: "construction")
        prepare(v)
        (bp["components"] || {}).each do |slot, ref|
          item = world.spawn(ref, into: v)
          begin
            gear.equip(v, item, at: slot, force: true)
          rescue ValidationError => e
            Log.warn("blueprint #{bp.id}: #{ref} at #{slot}: #{e.message}")
          end
        end
        set_owner(v, actor, by: actor)
        history!(v, actor, "built from blueprint #{bp.id}")
        proj["state"] = "done"
        proj["vehicle"] = v.id
        dirty(actor)
        components_changed(v)
        actor.send_text("{bgreen}#{v.name} is finished!{x}") if actor.is_a?(Character)
        publish(:constructed, actor: actor, vehicle: v, blueprint: bp.id)
        v
      end

      def fail_project(actor, proj, why)
        proj["state"] = "done"
        proj["failed"] = why
        dirty(actor)
        nil
      end

      # After a restart or login: timed stages continue.
      def resume_projects(actor)
        projects(actor).each do |p|
          next unless p["state"] == "working"

          schedule_stage(actor, p, p["until"].to_f - wall_now)
        end
      end

      def continue_project(actor)
        proj = projects(actor).find { |p| p["state"] == "ready" } or raise ValidationError, "You have nothing waiting to be built."
        advance(actor, proj)
      end
    end
  end
end
