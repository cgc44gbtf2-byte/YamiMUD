# frozen_string_literal: true

module YamiMUD
  module Property
    # What players and the Studio see of properties (mixed into
    # Property::System); validation, repair and safe deletion for staff.
    module Views
      def label(p) = "#{p.name} {dim}(#{p.type.name.downcase}){x}"

      def price_words(p)
        if (a = p.st["auction"])
          b = a["bid"]
          "at auction, #{b ? "highest bid #{money(a['currency'], b['amount'])}" : "from #{money(a['currency'], a['min'])}"}"
        elsif (price, cur = asking(p)) && price
          "for sale, #{money(currency(p, cur), price)}"
        end
      end

      def summary_line(p)
        bits = [p.owned? ? owners_text(p) : "unowned"]
        bits << "leased" if p.leased?
        (w = price_words(p)) && bits << w
        "#{label(p)} — #{bits.join(', ')}"
      end

      def here_text(c)
        p = c.room && at(c.room)
        return "This place isn't part of any property." unless p

        settle!(p)
        lines = ["{bwhite}#{p.name}{x} — #{summary_line(p).split(' — ', 2).last}"]
        roles = roles_of(c, p) - ["public"]
        lines << "You are here as: #{roles.empty? ? 'a visitor' : roles.join(', ')}."
        perms = perms_for(c, p)
        lines << "You may: #{perms.empty? ? 'look around' : perms.join(', ')}."
        lines << "{green}'property buy' to buy it.{x}" if asking(p) && !p.st["auction"]
        lines.join("\n")
      end

      def list_text(c, filter = nil)
        list = case filter.to_s
               when "", "all" then estates
               when "mine" then estates.select { |p| share_of(c, p).positive? || lease_member?(c, p.st["lease"]) || (p.st["roles"] || {}).key?(c.id) }
               when "sale", "forsale", "for", "listed" then estates.select { |p| asking(p) || p.st["auction"] }
               when "auctions", "auction" then estates.select { |p| p.st["auction"] }
               when "rent", "leased" then estates.select(&:leased?)
               else
                 t = @defs.find(:type, filter) or raise ValidationError, "List what? (mine, sale, auctions, leased, or a type)"
                 estates.select { |p| p.type.equal?(t) }
               end
        return "No properties." if list.empty?

        rows = list.sort_by(&:name).first(200).map { |p| "  #{summary_line(p)}" }
        rows << "  ... and #{list.size - 200} more" if list.size > 200
        "{bwhite}Properties{x} (#{list.size}):\n#{rows.join("\n")}"
      end

      def inspect_text(c, p)
        settle!(p)
        lines = ["{bwhite}#{p.name}{x} — #{Appearance::Grammar.with_article(p.type.name.downcase)}#{(t = current_tier(p)) ? " (#{t.name})" : ''}"]
        lines << p.description unless p.description.empty?
        lines << "Owned by: #{owners_text(p)}"
        if (l = p.st["lease"])
          lines << "Leased to #{owner_name(l['tenant'])}: #{money(l['currency'], l['rent'])} every #{l['period'].to_f.round(1)}h" \
                   "#{l['arrears'].to_i.positive? ? ", {red}#{l['arrears']} late{x}" : ''}#{l['sub'] ? ", sublet to #{owner_name(l['sub']['tenant'])}" : ''}"
        end
        (w = price_words(p)) && lines << w.capitalize
        if (ter = first_room(p) && tsys.respond_to?(:active?) && tsys.active? && tsys.innermost(first_room(p)))
          lines << "In: #{ter.name}"
        end
        lines << "Rooms: #{p.rooms.size} of #{max_rooms(p)} · storage #{loose_items(p)}/#{capacity(p, 'storage')} · furnishings #{used_slots(p)}/#{capacity(p, 'furnishing')}"
        lines << "Value: #{money(currency(p), appraisal(p))} (condition #{p.condition.round}%)#{p['rent'] ? " · rent #{money(currency(p), p['rent'])}" : ''}"
        lines << "Next tier: #{next_tier(p)&.name || 'none'}" unless @defs.tiers_for(p.type).empty?
        lines << "Remodelling: #{remodels_for(p).map(&:id).join(', ')}" unless remodels_for(p).empty?
        jobs = Array(p.st["jobs"])
        lines << "Work under way: #{jobs.map { |j| "#{j['template'] || j['tier']} (#{((j['ends'].to_f - now) / 60).ceil} min)" }.join(', ')}" unless jobs.empty?
        unless (r = roles_of(c, p) - ["public"]).empty?
          lines << "You: #{r.join(', ')} — #{perms_for(c, p).join(', ')}"
        end
        lines.join("\n")
      end

      def permissions_text(c, p)
        lines = ["{bwhite}Permissions of #{p.name}{x}"]
        (ROLES - %w[public]).each { |r| lines << "  #{r.ljust(10)} #{role_perms(p, r).join(', ')}" }
        (p.st["groups"] || {}).each { |n, g| lines << "  group #{n}: #{Array(g['perms']).join(', ')} (#{Array(g['members']).size})" }
        staff = (p.st["roles"] || {}).map { |id, r| "#{tsys.controller_name("c:#{id}")} (#{r})" }
        lines << "Staff: #{staff.join(', ')}" unless staff.empty?
        guests = (p.st["guests"] || {}).keys.map { |id| tsys.controller_name("c:#{id}") }
        lines << "Guests: #{guests.join(', ')}" unless guests.empty?
        lines << "Access: #{access_methods(p).join(', ')}#{p.st['code'] ? ' (a code is set)' : ''}"
        lines << "You may: #{perms_for(c, p).join(', ')}" if c
        lines.join("\n")
      end

      def charges_text(p, only = nil)
        settle!(p)
        names = charge_names(p)
        names = names.select { |n| n == only || (only == "maintenance" && n.start_with?("svc:")) } if only
        return "#{p.name} owes no #{only || 'charges'}." if names.empty?

        lines = ["{bwhite}#{only == 'tax' ? 'Taxes' : 'Charges'} of #{p.name}{x}"]
        names.each do |n|
          spec = charge_spec(p, n)
          ch = (p.st["charges"] || {})[n] || {}
          due = ch["due"] ? "next #{((ch['due'].to_f - now) / 3600).round(1)}h" : "not yet due"
          amt = exempt?(p, spec) ? "exempt" : money(currency(p, spec["currency"]), charge_amount(p, spec))
          lines << "  #{n.delete_prefix('svc:').ljust(14)} #{amt} every #{spec['every'].to_f.round(1)}h, #{due}#{ch['arrears'].to_i.positive? ? ", {red}#{ch['arrears']} unpaid{x}" : ''}"
        end
        lines.join("\n")
      end

      def finances_text(p)
        cur = currency(p)
        lines = ["{bwhite}Finances of #{p.name}{x}: the account holds #{money(cur, balance(p, cur))}"]
        Array(p.st["statement"]).last(20).reverse_each do |e|
          lines << "  #{Time.at(e['t'].to_i).utc.strftime('%m-%d %H:%M')} #{e['what'].ljust(16)} #{money(e['currency'], e['amount'].to_i.abs)}#{e['amount'].to_i.negative? ? ' out' : ''}"
        end
        lines.join("\n")
      end

      def history_text(p, n = 20)
        list = Array(p.st["history"]).last(n).reverse
        return "Nothing has happened to #{p.name} yet." if list.empty?

        (["{bwhite}History of #{p.name}{x}"] + list.map do |e|
          "  #{Time.at(e['t'].to_i).utc.strftime('%Y-%m-%d %H:%M')}  #{e['event']}  #{e.except('t', 'event').map { |k, v| "#{k} #{v.is_a?(Hash) ? v.to_json : v}" }.join(', ')}"
        end).join("\n")
      end

      # -- the Studio and the scripting API ---------------------------------------------------------

      def estate_h(p, detail: false)
        out = { "id" => p.id, "name" => p.name, "type" => p.type.id, "category" => p.type["category"], "state" => p.state, "owners" => p.owners,
                "owner_names" => owners_text(p), "rooms" => p.rooms, "listed" => asking(p)&.first, "auction" => !p.st["auction"].nil?,
                "leased" => p.leased?, "tier" => p.tier_id, "value" => appraisal(p), "origin" => p.defn.origin }
        return out unless detail

        out.merge("description" => p.description, "lease" => p.st["lease"], "listing" => p.st["listing"], "offer" => p.st["offer"],
                  "auction_state" => p.st["auction"], "roles" => p.st["roles"] || {}, "groups" => p.st["groups"] || {},
                  "permissions" => ROLES.to_h { |r| [r, role_perms(p, r)] }, "furniture" => furniture(p), "jobs" => p.st["jobs"] || [],
                  "charges" => charge_names(p).to_h { |n| [n, (p.st["charges"] || {})[n] || {}] }, "condition" => p.condition,
                  "capacity" => { "rooms" => max_rooms(p), "storage" => capacity(p, "storage"), "furnishing" => capacity(p, "furnishing") },
                  "used" => { "storage" => loose_items(p), "furnishing" => used_slots(p) }, "balance" => balance(p, currency(p)),
                  "statement" => Array(p.st["statement"]).last(50).reverse, "history" => Array(p.st["history"]).last(100).reverse,
                  "borders" => borders(p).map { |r, ex, to| { "room" => r.id, "dir" => ex.direction, "to" => to } },
                  "exterior" => exterior(p)&.id)
      end

      def validate
        out = @defs.problems.map { |pr| { "property" => nil, "problem" => pr, "severity" => "error" } }
        estates.each do |p|
          missing = p.rooms.reject { |r| world.room(r) }
          out << { "property" => p.id, "problem" => "no such rooms: #{missing.first(10).join(', ')}", "severity" => "error" } unless missing.empty?
          out << { "property" => p.id, "problem" => "#{p.rooms.size} rooms, more than its #{max_rooms(p)}", "severity" => "warning" } if p.rooms.size > max_rooms(p)
          sum = p.owners.values.sum
          out << { "property" => p.id, "problem" => "owners' shares add up to #{sum.round(3)}", "severity" => "error" } if p.owned? && (sum - 100).abs > 0.01
          out << { "property" => p.id, "problem" => "no way in or out", "severity" => "warning" } if missing.empty? && borders(p).empty?
          furniture(p).each_key do |iid|
            it = world.find(iid)
            unless it.is_a?(Item) && it.location.is_a?(Room) && at(it.location).equal?(p)
              out << { "property" => p.id, "problem" => "furniture #{iid} is gone or elsewhere", "severity" => "warning" }
            end
          end
          if (l = p.st["lease"]) && !p.owned?
            out << { "property" => p.id, "problem" => "leased (to #{l['tenant']}) but owned by nobody", "severity" => "error" }
          end
        end
        out
      end

      # Staff mend a property's state: furniture records of items that are
      # gone, missing added rooms, shares that don't add up (rescaled).
      def repair!(by, p)
        done = []
        furniture(p).keys.each do |iid|
          it = world.find(iid)
          next if it.is_a?(Item) && it.location.is_a?(Room) && at(it.location).equal?(p)

          p.st["furniture"].delete(iid)
          done << "dropped furniture #{iid}"
        end
        gone = Array(p.st["rooms_add"]).reject { |r| world.room(r) }
        unless gone.empty?
          p.st["rooms_add"] -= gone
          done << "dropped #{gone.size} missing rooms"
          reindex!
        end
        sum = p.owners.values.sum
        if p.owned? && (sum - 100).abs > 0.01
          p.st["owners"] = p.owners.transform_values { |s| (s * 100.0 / sum).round(6) }
          done << "rescaled shares"
        end
        history!(p, "repaired", by: actor_ref(by), why: done.join("; ")) unless done.empty?
        dirty!(p)
        done
      end

      # Staff take a property away safely: its lease ends (deposit back),
      # everyone inside is shown out, furniture and belongings are held for
      # whoever placed them, added rooms are removed (their contents to the
      # property's first room), its owners are cleared and its definition
      # disabled (a builder's record): nothing is destroyed.
      # Removes a property, all or nothing in one unit: the auction's bid
      # back, the lease's deposit, work not done refunded (its materials
      # too), offers void, people shown out, everything anyone left there
      # (at any depth) held for them, the rooms it added taken away (their
      # contents to its first room), its owners gone, and its definition
      # disabled. If any of it fails, all of it is put back: money, state,
      # items, people, rooms, the definition. Definitions are rebuilt once
      # it has committed.
      def delete!(by, p, why: nil)
        unit(p) do
          end_auction!(p, "property removed", by: by) if p.st["auction"]
          %w[listing offer lease_offer].each { |k| p.st.delete(k) }
          end_lease!(p, "ended", by: by) if p.st["lease"]
          Array(p.st["jobs"]).dup.each { |j| cancel_job!(p, j, "property removed") }
          p.st.delete("jobs")
          out = exterior(p) || recovery_room || world.room(@engine.config["game.start_room"].to_s)
          live_rooms(p).each do |r|
            r.actors.dup.each { |a| move_out!(a, out) if out && a.is_a?(Character) }
          end
          # (the marks protect what is held after the property is gone)
          hold_belongings!(p, depositors(p), "property removed")
          base = world.room(Array(p.defn["rooms"]).first.to_s)
          Array(p.st["rooms_add"]).each do |rid|
            r = world.room(rid) or next
            remove_room!(r, base)
          end
          p.st["rooms_add"] = []
          change_owners!(p, {}, by: by, method: "removed") if p.owned?
          history!(p, "deleted", by: actor_ref(by), why: why)
          disable_definition!(p)
          dirty!(p)
          publish(:property_deleted, property: p.id, by: by)
        end
        eco.after_commit { @engine.world_definitions_changed }
        true
      end

      def disable_definition!(p)
        geo = world.geography
        recs = (geo.records["property"] ||= {})
        had = recs.key?(p.id)
        before = Gear.deep_copy(recs[p.id])
        eco.on_rollback do
          had ? recs[p.id] = before : recs.delete(p.id)
          geo.mark_unsaved!
        end
        recs[p.id] = { "enabled" => false }
        geo.mark_unsaved!
      end
    end
  end
end
