# frozen_string_literal: true

module YamiMUD
  module Construction
    # What players, hooks, GMCP and the Studio see (mixed into
    # Construction::System). Views are copies: changing one changes nothing.
    module Views
      def structure_brief(st)
        { "id" => st["id"], "name" => st["name"], "blueprint" => st["blueprint"], "kind" => st["work"],
          "category" => blueprint_for(st)&.[]("category"), "owner" => st["owner"], "state" => state_of(st),
          "durability" => st["durability"].to_i, "max" => st["max"].to_i, "condition" => condition_of(st), "site" => st["site"],
          "rooms" => Array(st["rooms"]).size, "working" => working?(st) }
      end

      def structure_view(st)
        structure_brief(st).merge(
          "co_owners" => Array(st["co_owners"]), "owners" => owners_of(st), "property" => st["property"], "place" => st["place"],
          "zone" => st["zone"], "quality" => st["quality"].to_f, "room_ids" => Array(st["rooms"]), "dir" => st["dir"],
          "target" => st["target"], "locked" => st["locked"] ? true : false, "stock" => (st["stock"] || {}).dup,
          "output" => (st["output"] || {}).dup, "unpowered" => Array(st["unpowered"]), "objective" => st["objective"],
          "functions" => functions_of(st).keys, "built" => st["built"], "public" => st["public"] ? true : false
        )
      end

      def project_brief(p)
        s = current_stage(p)
        { "id" => p["id"], "name" => p["name"], "blueprint" => p["blueprint"], "kind" => p["kind"], "status" => p["status"],
          "owner" => p["owner"], "site" => p["site"], "stage" => s && s["id"], "stage_name" => s && s["name"],
          "stage_index" => p["stage"].to_i, "stages" => p["stages"].size, "progress" => (progress_of(p) * 100).round(1),
          "eta" => eta_of(p)&.round, "blocked" => p["blocked"] }.compact
      end

      def project_view(p)
        s = current_stage(p)
        project_brief(p).merge(
          "by" => p["by"], "public" => p["public"] ? true : false, "structure" => p["structure"], "dir" => p["dir"],
          "needs" => s ? stage_needs(s) : {}, "owed" => s ? stage_owed(s) : 0, "work_left" => s ? work_left(s).round(2) : 0,
          "contributors" => p["contributors"].dup, "contributions" => Gear.deep_copy(p["contrib"]),
          "workers" => p["workers"].map { |w| w.slice("id", "def", "name", "kind", "rate", "until") }, "spent" => p["spent"].dup,
          "stage_list" => p["stages"].map { |x| x.slice("id", "name", "materials", "cost", "seconds", "work", "delivered", "worked", "paid", "done") }
        )
      end

      def fmt_secs(n)
        n = n.to_f
        return "#{(n / 86_400).round(1)} days" if n >= 172_800
        return "#{(n / 3600).round(1)} hours" if n >= 3600
        return "#{(n / 60).round} minutes" if n >= 90

        "#{n.round} seconds"
      end

      def mats_text(h) = h.map { |ref, n| "#{n} x #{proto_name(ref)}" }.join(", ")

      def stage_text(s, room = nil)
        bits = []
        bits << mats_text(s["materials"]) unless (s["materials"] || {}).empty?
        bits << money(currency_at(room, s.dig("cost", "currency")), s["cost"]["amount"]) if (s.dig("cost", "amount") || 0).to_f.positive?
        bits << "#{s['work'].to_f.round(1).to_s.sub(/\.0\z/, '')} work" if s["work"].to_f.positive?
        bits << fmt_secs(s["seconds"]) if s["seconds"].to_f.positive?
        bits << "tools: #{Array(s['tools']).map { |t| tool_name(t) }.join(', ')}" unless Array(s["tools"]).empty?
        bits.empty? ? "nothing" : bits.join("; ")
      end

      # Blueprints, by category (those c could plan here are marked).
      def blueprints_text(c, category: nil)
        list = @defs.all(:blueprint).values
        list = list.select { |b| b["category"].to_s == category.to_s } if category
        return "There are no blueprints#{category ? ' of that kind' : ''}." if list.empty?

        out = ["{bold}Blueprints{x}"]
        shared = shared_names
        list.group_by { |b| b["category"].to_s }.sort_by { |cat, _| [@defs.category(cat)&.[]("order").to_i, cat] }.each do |cat, bs|
          out << "{cyan}#{@defs.category(cat)&.name || (cat.empty? ? 'Other' : cat.tr('_', ' ').capitalize)}{x}"
          bs.sort_by { |b| [b["order"].to_i, b.name] }.each do |b|
            ok = YamiMUD.best_effort("construction: can plan") { plan_refusal(c, b).nil? }
            stages = Registry.stages_of(b)
            # by name, as players type it; a name other packs share
            # shows the namespaced id that picks this one
            out << format("  %-34s %-10s%s", blueprint_label(b, shared), b["kind"], ok ? "" : " {dim}(not here){x}")
            out << "    {dim}#{stages.size == 1 ? stage_text(stages.first, c.room) : "#{stages.size} stages"}{x}"
          end
        end
        out << "{dim}'build inspect <blueprint>' shows one; 'build plan <blueprint> [direction]' plans it where you stand.{x}"
        out.join("\n")
      end

      # Why c can't plan bp where they stand, without a direction (nil: nothing stops it yet).
      def plan_refusal(c, bp)
        dirs = Array(bp["directions"])
        probe = %w[building expansion].include?(bp["kind"]) ? (dirs.first || (Sites::VECTORS.keys - c.room.exits.keys).first) : nil
        probe = c.room.exits.keys.first if bp["kind"] == "barrier"
        return nil if bp["kind"] == "link"

        site_context!(c, bp, c.room, dir: probe)
        nil
      rescue ValidationError => e
        e.message
      end

      # Names of blueprints more than one pack defines.
      def shared_names
        @defs.all(:blueprint).values.group_by { |b| b.name.downcase }
             .select { |_, bs| bs.map { |b| @defs.origin(:blueprint, b.id) }.uniq.size > 1 }.keys
      end

      def blueprint_label(b, shared = shared_names)
        return b.name unless shared.include?(b.name.downcase)

        "#{b.name} (#{[@defs.origin(:blueprint, b.id), b.id].compact.join(':')})"
      end

      def blueprint_text(c, bp)
        out = ["{bold}#{blueprint_label(bp)}{x} {dim}(#{bp['kind']}#{bp['category'] ? ", #{category_name(bp['category'])}" : ''}){x}"]
        out << bp["description"].to_s unless bp["description"].to_s.empty?
        Registry.stages_of(bp).each_with_index { |s, i| out << format("  %d. %-22s %s", i + 1, s["name"], stage_text(s, c.room)) }
        out << "Durability: #{bp['durability']}#{bp['material'] ? " (#{bp['material']})" : ''}"
        res = (bp["resistances"] || {}).map { |k, v| "#{k} #{v.to_i}%" }
        out << "Resistances: #{res.join(', ')}" unless res.empty?
        rooms = Array(bp["rooms"])
        out << "Rooms: #{rooms.map { |r| r['name'] }.join(', ')}" unless rooms.empty?
        fns = (bp["functions"] || {}).keys
        out << "Functions: #{fns.map { |f| f.tr('_', ' ') }.join(', ')}" unless fns.empty?
        u = bp["utilities"]
        if u
          bits = %w[produces consumes stores].filter_map { |k| (u[k] || {}).empty? ? nil : "#{k} #{u[k].map { |id, n| "#{n} #{@defs.utility(id)&.name&.downcase || id}" }.join(', ')}" }
          out << "Utilities: #{bits.join('; ')}" unless bits.empty?
        end
        m = bp["maintenance"]
        out << "Upkeep: #{[m['amount'].to_f.positive? ? money(currency_at(c.room, m['currency']), m['amount']) : nil, m['materials'] ? mats_text(m['materials']) : nil].compact.join(' and ')} every #{fmt_secs(m.fetch('every', 24).to_f * 3600)}" if m
        t = bp["tax"]
        out << "Tax: #{money(currency_at(c.room, t['currency']), t['amount'])} every #{fmt_secs(t.fetch('every', 24).to_f * 3600)}" if t
        ups = Array(bp["upgrades"]).filter_map { |id| @defs.blueprint(id)&.name }
        out << "Upgrades to: #{ups.join(', ')}" unless ups.empty?
        own = bp["ownership"] || {}
        out << "Built on: #{Array(own['on'] || PLACES).join(', ')}#{own['owners'] ? "; for #{Array(own['owners']).join(', ')}" : ''}"
        s = bp["site"] || {}
        out << "Ground: #{Array(s['terrain']).join(' or ')}" unless Array(s["terrain"]).empty?
        why = plan_refusal(c, bp)
        out << (why ? "{yellow}Here: #{why}{x}" : "{green}You could plan it here.{x}")
        out.join("\n")
      end

      def project_text(c, p)
        bp = @defs.blueprint(p["blueprint"])
        out = ["{bold}#{p['name']}{x} {dim}(#{p['id']}; #{p['kind']} of #{bp&.name || p['blueprint']}){x} #{p['status']}"]
        out << "For #{owner_name(p['owner'])}, planned by #{p.dig('by', 'name')}, at #{world.room(p['site'])&.name || p['site']}#{p['dir'] ? " (#{p['dir']})" : ''}#{p['public'] ? ' - a public work' : ''}."
        p["stages"].each_with_index do |s, i|
          mark = s["done"] ? "{green}done{x}" : (i == p["stage"].to_i && p["status"] == "active" ? "{yellow}now{x} " : "    ")
          out << format("  %s %d. %-20s %s", mark, i + 1, s["name"], stage_text(s, world.room(p["site"])))
        end
        if live_project?(p) && (s = current_stage(p))
          needs = stage_needs(s)
          out << "Still needed: #{mats_text(needs)}" unless needs.empty?
          out << "Still to pay: #{money(currency_at(world.room(p['site']), s.dig('cost', 'currency')), stage_owed(s))}" if stage_owed(s).positive?
          out << "Work left: #{work_left(s).round(1)}" if work_left(s).positive?
          out << "This stage is done in #{fmt_secs([s['ready_at'].to_f - now, 0].max)}." if s["ready_at"] && stage_supplied?(s) && stage_worked?(s)
          eta = eta_of(p)
          out << "Estimated completion: #{fmt_secs(eta)}." if eta
        end
        out << "Progress: #{(progress_of(p) * 100).round}%"
        out << "{yellow}Held up: #{p['blocked']}.{x}" if p["blocked"] && live_project?(p)
        out << "Workers: #{p['workers'].map { |w| "#{w['name']}#{w['until'] ? " (#{fmt_secs([w['until'] - now, 0].max)} left)" : ''}" }.join(', ')}" unless p["workers"].empty?
        spent = p["spent"].select { |_, n| n.to_i.positive? }
        out << "Spent: #{spent.map { |cur, n| money(cur, n) }.join(', ')}" unless spent.empty?
        unless p["contrib"].empty?
          out << "Contributions:"
          p["contrib"].each_value do |r|
            bits = [r["materials"].empty? ? nil : mats_text(r["materials"]), r["money"].to_i.positive? ? "money" : nil,
                    r["work"].to_f.positive? ? "#{r['work'].round(1)} work" : nil].compact
            out << "  #{r['name']}: #{bits.join('; ')}"
          end
        end
        out << "May contribute: #{p['contributors'].values.join(', ')}" unless p["contributors"].empty?
        out.join("\n")
      end

      def structure_text(c, st)
        bp = blueprint_for(st)
        out = ["{bold}#{st['name']}{x} {dim}(#{st['id']}; #{bp&.name || st['blueprint']}){x} #{state_of(st)}"]
        p = property_of(st)
        out << (p ? "Part of #{p.name} (#{props.owners_text(p)})." : "Owned by #{owners_of(st).map { |r| owner_name(r) }.join(', ')}#{st['public'] ? ' - a public work' : ''}.")
        out << "At #{site_of(st)&.name || st['site']}#{st['dir'] ? ", #{st['dir']}" : ''}#{Array(st['rooms']).empty? ? '' : "; #{Array(st['rooms']).size} room#{'s' unless Array(st['rooms']).size == 1}"}."
        out << "Durability: #{st['durability']}/#{st['max']} (#{condition_of(st)}%), quality #{st['quality'].to_f.round}#{bp&.[]('material') ? ", #{bp['material']}" : ''}."
        fns = functions_of(st).keys
        out << "Functions: #{fns.map { |f| f.tr('_', ' ') }.join(', ')}#{working?(st) ? '' : ' {yellow}(not working){x}'}" unless fns.empty?
        out << "{yellow}Short of: #{Array(st['unpowered']).map { |u| @defs.utility(u)&.name&.downcase || u }.join(', ')}.{x}" unless powered?(st)
        network_status(st).each { |u| out << "  #{u['name']}: makes #{u['produced'].round(1)}, uses #{u['consumed'].round(1)}, stored #{u['stored']}/#{u['capacity'].round(1)} #{u['unit']}" } if utilities_of(st)
        stock = (st["stock"] || {}).select { |_, n| n.to_i.positive? }
        out << "Stock: #{mats_text(stock)}" unless stock.empty?
        outp = (st["output"] || {}).select { |_, n| n.to_i.positive? }
        out << "To collect: #{mats_text(outp)}" unless outp.empty?
        (st["charges"] || {}).each do |kind, ch|
          spec = bp&.[](kind) or next
          out << "#{kind.capitalize}: #{money(currency_at(site_of(st), spec['currency']), spec['amount'])}, next in #{fmt_secs([ch['due'].to_f - now, 0].max)}#{ch['missed'].to_i.positive? ? " {red}(#{ch['missed']} missed){x}" : ''}"
        end
        ups = Array(bp&.[]("upgrades")).filter_map { |id| @defs.blueprint(id) }
        out << "Can become: #{ups.map(&:name).join(', ')}" unless ups.empty?
        out << "A warfare objective (#{st['objective']})." if st["objective"]
        if abandoned?(st)
          wait = st["abandoned_at"].to_f + (policy("claim_days").to_f * 86_400) - now
          out << (wait.positive? ? "Abandoned: it can be claimed in #{fmt_secs(wait)}." : "Abandoned: 'build claim' makes it yours.")
        end
        mine = property_of(st) ? nil : perms_for(c, st)
        out << "You may: #{mine.empty? ? 'nothing' : mine.join(', ')}." if mine
        out.join("\n")
      end

      def permissions_text(st)
        return "#{st['name']} stands on #{property_of(st).name}: its access is the property's ('property permissions')." if property_of(st)

        out = ["{bold}Access to #{st['name']}{x}"]
        ROLES.each { |r| out << format("  %-10s %s", r, role_perms(st, r).join(", ").then { |x| x.empty? ? "-" : x }) }
        roles = (st["roles"] || {}).map { |_, r| "#{r['name']} (#{r['role']})" }
        out << "Appointed: #{roles.join(', ')}" unless roles.empty?
        guests = (st["guests"] || {}).select { |_, g| g["until"].to_f > now }.map { |_, g| g["name"] }
        out << "Guests: #{guests.join(', ')}" unless guests.empty?
        kept = (st["restricted"] || {}).map { |rid, role| "#{world.room(rid)&.name || rid} (#{role})" }
        out << "Kept rooms: #{kept.join(', ')}" unless kept.empty?
        out << "Doors: #{doors_of(st).empty? ? 'none' : (st['locked'] ? 'locked' : 'unlocked')}; keys made: #{st['keys'].to_i}."
        out.join("\n")
      end

      def structures_text(c, list, title)
        return "#{title}: none." if list.empty?

        out = ["{bold}#{title}{x}"]
        list.each do |st|
          out << format("  %-6s %-28s %-10s %5.1f%%  %s", st["id"], st["name"][0, 28], state_of(st), condition_of(st), site_of(st)&.name || st["site"])
        end
        _ = c
        out.join("\n")
      end

      def projects_text(list, title)
        return "#{title}: none." if list.empty?

        out = ["{bold}#{title}{x}"]
        list.each do |p|
          out << format("  %-6s %-28s %-9s %3d%%  %s", p["id"], p["name"][0, 28], p["status"], (progress_of(p) * 100).round,
                        world.room(p["site"])&.name || p["site"])
        end
        out.join("\n")
      end

      # For the Studio: everything about one record.
      def structure_detail(st)
        Gear.deep_copy(st).merge("view" => structure_view(st), "owner_name" => owner_name(st["owner"]),
                                 "utilities" => utilities_of(st) ? network_status(st) : [],
                                 "room_list" => rooms_of(st).map { |r| { "id" => r.id, "name" => r.name, "exits" => r.exits.transform_values { |e| e.to.to_s } } })
      end

      def stats_h
        { "enabled" => active?, "blueprints" => @defs.ids(:blueprint).size, "structures" => @structures.size,
          "projects" => live_projects.size, "rooms" => made_rooms_total, "last_tick_ms" => @last_tick_ms }
      end
    end
  end
end
