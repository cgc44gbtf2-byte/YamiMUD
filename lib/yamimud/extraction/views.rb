# frozen_string_literal: true

module YamiMUD
  module Extraction
    # How it looks (mixed into Extraction::System), through the
    # presentation system: widths, themes, screen readers. And the
    # Extraction.* GMCP packages (docs/EXTRACTION.md#gmcp).
    module Views
      def fmt_for(viewer) = viewer.is_a?(Presentation::Format) ? viewer : @engine.presentation.format_for(viewer)
      def cap(s) = s.to_s.sub(/\A./, &:upcase)

      # What a character knows of a deposit's amount, in words (and numbers
      # once surveyed).
      def amount_text(c, dep)
        return "worked out" if dep.exhausted?

        settle(dep)
        est = person(c).known.dig(dep.id, "est")
        word = amount_word(dep.fraction)
        est.is_a?(Array) ? "#{word} (about #{est[0] == est[1] ? est[0] : "#{est[0]}-#{est[1]}"})" : word
      end

      def view_resources(viewer, c)
        f = fmt_for(viewer)
        list = visible_deposits(c)
        out = [f.header("Resources here")]
        if list.empty?
          out << "You see nothing here to extract."
        else
          rows = list.map do |d|
            res = (d["resources"] || {}).keys.filter_map { |r| @defs.resource(r)&.name }.join(", ")
            [d.name, res, amount_text(c, d), extractors_on(d).to_s]
          end
          out << f.table(rows, headers: %w[Deposit Yields Amount Working])
        end
        acts = @defs.all(:activity).values.select { |a| a["command"] }.map { |a| a["command"] }.uniq
        dn = Commands::Builtin::ExtractionCommands.cmd_name("resources")
        out << f.hint("Commands: #{acts.join(', ')}; '#{dn} inspect <deposit>', 'extraction' for what you are doing.") unless acts.empty?
        out.join("\n")
      end

      def view_deposit(viewer, c, dep, staff: false)
        f = fmt_for(viewer)
        settle(dep)
        rows = [["Amount", amount_text(c, dep)]]
        rows << ["Exact", "#{dep.remaining.round(2)} of #{dep.capacity.round(2)}"] if staff
        (dep["resources"] || {}).each do |rid, w|
          r = @defs.resource(rid) or next
          rows << [r.name, [r["category"] && @defs.category(r["category"])&.name, r["rarity"], (staff ? "weight #{w}" : nil)].compact.join(", ")]
          if (p = r["processing"]) && (p["refines_to"] || p["recipe"])
            rows << ["Processing", "refined into #{world.prototype(p['refines_to'])&.name || p['refines_to'] || p['recipe']}"]
          end
        end
        rows << ["Kind", dep.kind]
        rows << ["Difficulty", dep["difficulty"].to_i.to_s] if dep["difficulty"].to_f.positive?
        rows << ["Regrowth", regen_text(dep)]
        rows << ["Owner", dep["owner"]] if dep["owner"]
        if (fee = fee_for(c, dep, 1))
          rows << ["Fee", "#{fee[0]} #{fee[1]} #{dep.dig_fee('per') == 'cycle' ? 'a turn' : 'a unit'}"]
        end
        rows << ["Access", access_ok(c, dep)[0] ? "open to you" : "not open to you"]
        if dep["extractors"].to_i.positive?
          rows << ["Working", "#{extractors_on(dep)} of at most #{dep['extractors']}"]
        end
        rows << ["Condition", (dep.state.fx.empty? ? "-" : dep.state.fx.join(', '))] if dep.state && staff
        rows << ["Degradation", "#{(dep.state.deg * 100).round(1)}%"] if dep.state && staff
        [f.header(cap(dep.name)), (dep["description"] ? f.wrap(dep["description"].to_s) : nil), f.kv(rows)].compact.join("\n")
      end

      def regen_text(dep)
        return "none (worked out for good)" if dep.exhausted?
        return "none: it does not grow back" unless dep.renewable?

        case regen_model(dep)
        when "none" then "none"
        when "assisted" then "only when tended"
        when "seasonal" then "with the seasons"
        when "environmental" then "with the weather"
        when "conditional" then "under the right conditions"
        else "it grows back"
        end
      end

      def view_status(viewer, c)
        f = fmt_for(viewer)
        proj = project_of(c)
        return "You aren't working anything." unless proj

        act = @defs.activity(proj.act)
        dep = proj.dep && deposit_by_id(proj.dep)
        left = [(proj.ends.to_f - now), 0].max.round
        [f.header("Extraction"),
         f.kv([["Doing", act ? act.name : proj.act], ["Deposit", dep ? dep.name : "-"],
               ["Turn", "#{proj.cycle} of #{proj.cycles}"], ["Next result", "in #{left} s"]]),
         f.hint("'stop' to stop.")].join("\n")
      end

      def view_machine(viewer, item)
        f = fmt_for(viewer)
        s = machine_status(item)
        rows = [["Deposit", s["deposit_name"] || "not installed"], ["Running", s["running"] ? "yes" : "no"],
                ["Rate", "#{s['rate']} an hour"], ["Stored", "#{s['stored']}#{s['storage'] ? " of #{s['storage']}" : ''}"],
                ["Durability", "#{s['durability'].round(1)} of #{s['max_durability'].round(1)}"], ["Produced", s["produced"].to_s]]
        rows.insert(2, ["Fuel", "#{s['fuel']}#{s['fuel_capacity'] ? " of #{s['fuel_capacity']}" : ''}"]) if s["fuel_capacity"]
        [f.header(cap(item.name)), f.kv(rows)].join("\n")
      end

      # -- GMCP ---------------------------------------------------------------------------------

      def register_gmcp
        %w[Extraction.Status Extraction.Deposits].each { |n| @engine.register_gmcp_package(n, owner: :extraction) { active? && policy("protocol") } }
      end

      def protocol_dirty(c)
        return unless policy("protocol") && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        proj = project_of(c)
        status = if proj
                   act = @defs.activity(proj.act)
                   { "active" => true, "activity" => proj.act, "name" => act&.name, "deposit" => proj.dep, "cycle" => proj.cycle,
                     "cycles" => proj.cycles, "remaining" => [(proj.ends.to_f - now), 0].max.round(1) }
                 else
                   { "active" => false }
                 end
        YamiMUD.best_effort("extraction: gmcp") { s.gmcp("Extraction.Status", status) } if !s.respond_to?(:gmcp?) || s.gmcp?("Extraction.Status")
        send_deposits(c)
      end

      def send_deposits(c)
        s = c.respond_to?(:session) && c.session or return
        return unless policy("protocol") && s.respond_to?(:gmcp) && (!s.respond_to?(:gmcp?) || s.gmcp?("Extraction.Deposits"))

        list = c.room ? visible_deposits(c).map { |d| { "id" => d.id, "name" => d.name, "amount" => amount_word(d.fraction) } } : []
        YamiMUD.best_effort("extraction: gmcp") { s.gmcp("Extraction.Deposits", { "room" => c.room&.id, "deposits" => list }) }
      end
    end
  end
end
