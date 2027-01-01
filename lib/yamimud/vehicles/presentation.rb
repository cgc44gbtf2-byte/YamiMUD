# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # What players see (mixed into System): status and diagnostics text,
    # room listings, messages to those aboard, and the Char.Vehicle GMCP
    # package and MSDP variables (change-driven, coalesced every
    # protocol_interval, sent only to those aboard or controlling).
    module Presentation
      def mark(v) = (@changed[v] = true if v)

      # Everyone aboard (and the remote operator) who can read.
      def audience(v)
        list = occupants_of(v).select { |o| o.is_a?(Character) }
        list += interior_rooms(v).flat_map(&:characters) if interior_of(v)
        if (r = vd(v)["rem"]) && (op = resolve(r))
          list << op
        end
        list.uniq.select { |p| p.is_a?(Character) } # only players have clients
      end

      def tell_occupants(v, text, controller_too: false)
        to = audience(v)
        c = controller(v)
        to << c if controller_too && c.is_a?(Character) && !to.include?(c)
        to.each { |p| p.send_text(text) }
      end

      # -- text -------------------------------------------------------------------------------

      def resource_line(v)
        return nil unless rpg.resources? && rpg.block(v)

        rpg.block(v).resource_ids.map do |id|
          d = rpg.defs.resource(id)
          "#{d.name} #{rpg.resource_value(v, id).to_f.round}/#{rpg.resource_max(v, id).to_f.round}"
        end.join(", ")
      end

      def status_text(v, viewer)
        sp = spec(v)
        lines = [Commands::Views.heading(viewer, v.name, "#{category(v)&.name || noun(v)}, #{scale_def(v)&.name || sp['scale']}#{" reg #{own(v)['reg']}" if own(v)['reg']}")]
        lines << "Owner: #{owner_name(v)}#{own(v)['rent'] ? " (rented by #{own(v)['rent']['to'].to_s[2..].to_s.capitalize})" : ''}"
        st = active_states(v)
        state = destroyed?(v) ? "{red}wrecked{x}" : (biological?(v) ? "alive" : (powered?(v) ? "{green}running{x}" : "{dim}off{x}"))
        lines << "State: #{state}#{st.empty? ? '' : " (#{st.map { |s| @defs.state(s)&.name || s }.join(', ')})"}"
        lines << "Mode: #{mode(v)}, moving #{(@defs.mode(current_mode(v))&.name || current_mode(v)).to_s.downcase}, " \
                 "throttle #{((vd(v)['thr'] || 0.6).to_f * 100).round}%#{moving?(v) ? ', under way' : ''}" unless current_mode(v).nil?
        if (r = resource_line(v)) && !r.empty?
          lines << r
        end
        unless channels(v).empty?
          lines << "Power: #{allocation(v).map { |c, n| "#{c.to_s.tr('_', ' ')} #{n.round}%" }.join(', ')} (balance #{(power_balance(v) * 100).round}%)"
        end
        crew = occupants_by_position(v).reject { |_, l| l.empty? }
        lines << "Aboard: #{crew.map { |p, l| "#{position_name(v, p)}: #{l.map(&:pn).join(', ')}" }.join('; ')}" unless crew.empty?
        free = positions(v).keys.select { |k| seat_free?(v, k) }
        lines << "Free: #{free.map { |k| position_name(v, k) }.join(', ')}" unless free.empty?
        if (nav = vd(v)["nav"])
          lines << "Autopilot: #{world.room(nav['dest'].to_s)&.name || nav['dest']} (#{Array(nav['route']).size} steps)"
        end
        if (o = orders(v)) && o["o"]
          lines << "Orders: #{o['o']}"
        end
        unless (dis = Array(vd(v)["dis"])).empty?
          lines << "{red}Disabled: #{dis.join(', ')}{x}"
        end
        if biological?(v) && (m = vd(v)["mount"])
          lines << "Trust #{m['trust'].to_f.round}, loyalty #{m['loyalty'].to_f.round}, fear #{m['fear'].to_f.round}, training #{m['train'].to_f.round}"
        end
        lines << "Cargo: #{cargo_items(v).size} item#{'s' unless cargo_items(v).size == 1}" if engineering(v)["cargo_capacity"].positive?
        lines.concat(@engine.environs.vessel_text(v)) if @engine.environs.vessel?(v)
        g = @engine.gear # (1.0.0: a mount's barding, a mech's plating: its own equipment ranks)
        lines.concat(g.rank_lines(v)) if g.enabled?
        lines << "{dim}You are #{position_of(viewer) ? "at the #{position_name(v, position_of(viewer))} position" : 'not aboard'}.{x}" if viewer
        lines.join("\n")
      end

      def components_text(v)
        list = components(v)
        return "#{v.name} has no installed components." if list.empty?

        lines = ["{bwhite}#{v.name}: components{x}"]
        list.sort_by { |_, keys, _, _| keys.first.to_s }.each do |item, keys, d, f|
          view = gear.view(item)
          cond = view.max_durability ? "#{(100.0 * view.durability.to_f / [view.max_durability.to_f, 0.001].max).round}%" : "-"
          lines << format("  %-18s %-28s %-10s %s%s", keys.join(","), item.name, d["kind"] || (view.weapon ? "weapon" : view.category),
                          cond, f.zero? ? " {red}(not working){x}" : "")
        end
        e = engineering(v)
        lines << format("Mass %.0f%s, power %.1f / draw %.1f, heat %.1f / cooling %.1f, cargo %.0f/%.0f",
                        e["mass"], e["max_mass"] ? "/#{e['max_mass'].round}" : "", e["power"], e["total_draw"], e["heat"], e["cooling"],
                        e["cargo"], e["cargo_capacity"])
        lines.join("\n")
      end

      def diagnostics_text(v)
        lines = [components_text(v)]
        d = damage_def(v)
        if d
          (d["parts"] || {}).each_key { |p| lines << format("  %-14s %3d%%", p.tr("_", " "), part_condition(v, p).round) }
        end
        unless (fx = Array(vd(v)["dfx"])).empty?
          lines << "{yellow}Damage effects: #{fx.join(', ')}{x}"
        end
        lines << "Mobility #{(condition_mobility(v) * 100).round}%, sensors #{((vd(v)['sen'] || 1.0).to_f * 100).round}%"
        lines.join("\n")
      end

      def crew_text(v)
        lines = ["{bwhite}#{v.name}: positions{x}"]
        positions(v).each do |pos, p|
          people = Array(vd(v).dig("occ", pos)).map { |r| resolve(r)&.pn || "someone (away)" } # (names as each reader knows them)
          caps = capabilities(v, pos)
          lines << format("  %-14s %-24s %s%s", position_name(v, pos), people.empty? ? "-" : people.join(", "), caps.join(" "),
                          p["room"] ? " [#{interior_room_for(v, pos)&.name}]" : "")
        end
        lines.join("\n")
      end

      def sensors_text(v, viewer = nil)
        contacts = scan(v)
        return "#{v.name}'s sensors show nothing." if contacts.empty?

        lock = vd(v).dig("lk", "t")
        (["{bwhite}Contacts{x}"] + contacts.first(20).map do |c|
          where = c.rooms.zero? ? "here" : "#{c.rooms} #{c.direction}"
          format("  %-28s %-12s %-8s %3d%%%s", contact_label(c, viewer), where, c.sensor, (c.strength * 100).round, c.entity.id == lock ? " {bgreen}[locked]{x}" : "")
        end).join("\n")
      end

      # -- room view -------------------------------------------------------------------------------

      # World view extension (Commands::Views.room): vehicles here, and who
      # rides what. Riders are listed with their mount, not on their own.
      # Vehicles follow perception as people do (0.22.2): none unlisted
      # (dark, hidden), a shape in dim light ("A vehicle is here.").
      def room_lines(room, viewer)
        app = world.appearance
        seeing = app&.active? && viewer
        room.vehicles.filter_map do |v|
          level = seeing ? app.perception(viewer, v) : :full
          next if level == :none

          riders = occupants_by_position(v).values.flatten.reject { |o| inside?(o, v) }
          riders = riders.select { |o| o.equal?(viewer) || app.perceives?(viewer, o) } if seeing
          tag = level == :vague ? "" : (destroyed?(v) ? " {red}(wrecked){x}" : (parked?(v) ? " {dim}(parked){x}" : ""))
          on = riders.empty? ? "" : " #{riders.map { |o| o.equal?(viewer) ? 'you' : o.pn }.join(', ')} #{riders.size == 1 && !riders.first.equal?(viewer) ? 'is' : 'are'} aboard."
          name = seeing ? Appearance::Grammar.cap(app.display_name(v, viewer)) : v.name
          fx = seeing && level == :full && app.effects_on? ? app.room_phrase(v, viewer, level) : nil # (its own effects)
          "{cyan}#{name} is here#{fx ? ", #{fx}{cyan}" : ''}.#{tag}{x}#{on}"
        end
      end

      # A mount listed with its rider; riders not listed alone.
      def actor_line(actor, viewer)
        if (v = @aboard[actor]) && !inside?(actor, v)
          return :hide if v.is_a?(Vehicle) || actor.equal?(viewer)

          verb = biological?(v) ? "riding" : "aboard"
          app = world.appearance
          fx = app&.active? && app.effects_on? && app.perception(viewer, actor) == :full ? app.room_phrase(actor, viewer, :full) : nil
          return "{bwhite}#{actor.pn} is here, #{verb} #{v.name}#{fx ? ", #{fx}{bwhite}" : ''}.{x}" # (the rider's own effects)
        end
        nil
      end

      # -- protocols -------------------------------------------------------------------------------

      def payload(v, viewer)
        out = { "id" => v.id, "name" => v.name, "category" => spec(v)["category"], "scale" => spec(v)["scale"],
                "nature" => nature(v), "state" => destroyed?(v) ? "wrecked" : (powered?(v) ? "running" : "off"),
                "states" => active_states(v), "mode" => mode(v), "movement" => current_mode(v),
                "throttle" => (vd(v)["thr"] || 0.6).to_f.round(2), "speed" => (vd(v)["spd"] || 0).to_f.round(2), "moving" => moving?(v),
                "position" => position_of(viewer), "controlling" => controller(v).equal?(viewer) }
        if rpg.resources? && rpg.block(v)
          out["resources"] = rpg.block(v).resource_ids.to_h { |id| [id, [rpg.resource_value(v, id).to_f.round(1), rpg.resource_max(v, id).to_f.round(1)]] }
        end
        out["power"] = allocation(v) unless channels(v).empty?
        out["crew"] = occupants_by_position(v).transform_values { |l| l.map(&:pn) }.reject { |_, l| l.empty? }
        out["components"] = components(v).map { |i, keys, d, f| { "slot" => keys.first, "name" => i.name, "kind" => d["kind"], "ok" => f.positive?, "condition" => (f * 100).round } }
        out["cargo"] = cargo_items(v).size
        out["disabled"] = Array(vd(v)["dis"]) unless Array(vd(v)["dis"]).empty?
        if (t = lock_target(v))
          c = t.is_a?(Actor) ? scan(v).find { |x| x.entity.equal?(t) } : nil
          out["lock"] = c ? contact_label(c, viewer) : (t.is_a?(Actor) ? t.pn : t.name)
        end
        out["weapons"] = Array(weapon_items(v)).map(&:name) unless biological?(v)
        out["combat"] = combat.enabled? && combat.engaged?(v)
        out["route"] = Array(vd(v).dig("nav", "route")).size if vd(v)["nav"]
        env = @engine.environs.vessel_payload(v)
        out["environment"] = env if env
        out
      end

      # Coalesced: each changed vehicle once per interval, to those aboard
      # or controlling (never anyone else), and only when the payload changed.
      def flush_protocols
        @sent.delete_if { |s, _| s.closed? }
        return if @changed.empty?

        list = @changed.keys
        @changed.clear
        list.each do |v|
          next unless v.world

          audience(v).each do |p|
            s = p.session or next
            send_vehicle(s, vehicle: v)
            s.protocols&.msdp_update!
          end
        end
      end

      def send_vehicle(session, force: false, vehicle: nil)
        char = session&.character or return
        v = vehicle || @aboard[char] || vd_remote_of(char)
        data = v ? payload(v, char) : { "id" => nil }
        return if !force && @sent[session] == data

        @sent[session] = data
        session.gmcp("Char.Vehicle", data) if config("gmcp", true)
      end

      def register_gmcp
        %w[Char.Vehicle].each { |n| @engine.register_gmcp_package(n, owner: :vehicles) { enabled? && config("gmcp", true) } }
      end

      def register_msdp
        return unless @engine.respond_to?(:register_msdp_variable)

        @engine.unregister_msdp_owner(:vehicles)
        return unless enabled?

        cur = ->(s) { (c = s.character) && (@aboard[c] || vd_remote_of(c)) }
        @engine.register_msdp_variable("VEHICLE", owner: :vehicles) { |s| cur.(s)&.name.to_s }
        @engine.register_msdp_variable("VEHICLE_STATE", owner: :vehicles) do |s|
          (v = cur.(s)) ? (destroyed?(v) ? "wrecked" : (powered?(v) ? "running" : "off")) : ""
        end
        @engine.register_msdp_variable("VEHICLE_SPEED", owner: :vehicles) { |s| (v = cur.(s)) ? ((vd(v)["spd"] || 0).to_f * 100).round.to_s : "" }
        @engine.register_msdp_variable("VEHICLE_HULL", owner: :vehicles) do |s|
          v = cur.(s)
          vid = v && vital_for(v)
          vid && rpg.block(v)&.has_resource?(vid) ? rpg.resource_value(v, vid).to_f.round.to_s : ""
        end
        @engine.register_msdp_variable("VEHICLE_POSITION", owner: :vehicles) { |s| (c = s.character) ? position_of(c).to_s : "" }
      end
    end
  end
end
