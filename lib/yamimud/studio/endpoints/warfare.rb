# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Faction Warfare workspace (1.0.0).
      #
      # Definitions (builders): faction types, factions, diplomatic states,
      # relations, war rules, objectives, rewards and supplies, live and in
      # the geography draft, with the problems a draft would add. They are
      # records, edited and published with the Studio's records and drafts
      # (validation, review, publishing, rollback): nothing here writes them.
      #
      # Monitoring (builders): factions, diplomacy, wars in progress, every
      # objective's state and capture progress, supplies, contributions,
      # history, validation, and a read-only simulation of a capture under
      # this world's formulas.
      #
      # Administration (admins, audited): end a war, set an objective, a
      # relation or supplies, dissolve a faction, run a tick; the audit.
      module Warfare
        ROUTES = [
          ["GET", "/api/warfare/defs", :warfare_defs],
          ["GET", "/api/warfare/overview", :warfare_overview],
          ["GET", "/api/warfare/faction", :warfare_faction],
          ["GET", "/api/warfare/war", :warfare_war],
          ["GET", "/api/warfare/history", :warfare_history],
          ["GET", "/api/warfare/validate", :warfare_validate],
          ["GET", "/api/warfare/simulate", :warfare_simulate],
          ["GET", "/api/warfare/audit", :warfare_audit],
          ["POST", "/api/warfare/admin", :warfare_admin, true]
        ].freeze

        def warfare_sys = @engine.warfare

        def warfare_defs(ctx, _p)
          ctx.require!("build")
          s = warfare_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Warfare::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "permissions" => YamiMUD::Warfare::PERMISSIONS, "objective_kinds" => YamiMUD::Warfare::OBJECTIVE_KINDS,
                  "objective_states" => YamiMUD::Warfare::OBJECTIVE_STATES, "requirements" => YamiMUD::Warfare::REQUIREMENTS,
                  "contributions" => YamiMUD::Warfare::CONTRIBUTIONS, "reward_types" => YamiMUD::Warfare::REWARD_TYPES,
                  "consequences" => YamiMUD::Warfare::CONSEQUENCES, "phases" => YamiMUD::Warfare::WAR_PHASES,
                  "templates" => warfare_templates }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Warfare::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # Starter records for the "new record" dialog (one per kind).
        def warfare_templates
          {
            "war_faction" => { "name" => "New faction", "npc" => true, "open" => false },
            "war_faction_type" => { "name" => "Company", "player" => true, "max_members" => 50 },
            "war_diplomacy_state" => { "name" => "Truce", "relation" => "neutral", "non_aggression" => true, "proposal" => true, "hours" => 24, "after" => "hostile" },
            "war_relation" => { "state" => "rival" },
            "war_rule" => { "name" => "Border war", "preparation_hours" => 1, "max_hours" => 72, "victory" => { "score" => 500 },
                            "pvp" => { "enabled" => true }, "peace" => { "state" => "ceasefire" } },
            "war_objective" => { "name" => "Capture point", "kind" => "capture_point", "requires" => ["occupation"],
                                 "capture_seconds" => 120, "points" => 5, "value" => 100 },
            "war_reward" => { "name" => "Spoils", "entries" => [{ "type" => "currency", "amount" => 50, "who" => "contributors" }] },
            "war_supply" => { "name" => "Rations", "unit" => "crate", "items" => {} }
          }
        end

        def warfare_overview(ctx, _p)
          ctx.require!("build")
          s = warfare_sys
          return { "enabled" => false } unless s.active?

          objs = (s.defs.all(:objective).values + s.structure_defs).map { |d| s.objective_brief(d) }
          { "enabled" => true, "stats" => s.stats_h,
            "factions" => s.factions.sort_by { |f| f["name"] }.map { |f| s.faction_brief(f) },
            "wars" => s.live_wars.map { |w| s.war_brief(w) }, "objectives" => objs,
            "proposals" => s.proposals_list,
            "relations" => warfare_relations(s), "history" => s.finished_wars(20) }
        end

        def warfare_relations(s)
          list = s.factions
          out = []
          list.each_with_index do |a, i|
            list[(i + 1)..].each do |b|
              st = s.state_between(a["id"], b["id"])
              next if st == "neutral"

              out << { "a" => a["id"], "b" => b["id"], "state" => st, "relation" => s.state_def(st)["relation"] }
            end
          end
          out
        end

        def warfare_faction(ctx, p)
          ctx.require!("build")
          s = warfare_sys
          raise ValidationError, "Warfare is not enabled." unless s.active?

          f = s.find_faction(str(p, "id")) or raise NotFound, "no faction #{p['id']}"
          s.faction_brief(f, detail: true)
        end

        def warfare_war(ctx, p)
          ctx.require!("build")
          s = warfare_sys
          raise ValidationError, "Warfare is not enabled." unless s.active?

          w = s.war(str(p, "id")) or raise NotFound, "no war #{p['id']}"
          s.war_view(w).merge("rankings" => s.rankings(w, 50), "log" => Array(w["log"]).last(100).reverse,
                              "rewards_paid" => (w["paid"] || {}).size, "settled" => w["settled"])
        end

        def warfare_history(ctx, p)
          ctx.require!("build")
          s = warfare_sys
          { "wars" => s.finished_wars(int(p, "limit", 100)),
            "rankings" => s.active? ? s.war_rankings(20) : {} }
        end

        def warfare_validate(ctx, _p)
          ctx.require!("build")
          { "problems" => warfare_sys.validate }
        end

        def warfare_simulate(ctx, p)
          ctx.require!("build")
          s = warfare_sys
          raise ValidationError, "Warfare is not enabled." unless s.active?

          num = ->(k, d) { (v = p[k]).nil? || v.to_s.empty? ? d : Float(v.to_s, exception: false) || raise(ValidationError, "#{k} must be a number") }
          s.simulate(str(p, "objective"), attackers: num.("attackers", 1).to_i.clamp(1, 10_000),
                                          defenders_online: num.("defenders", 0).to_i.clamp(0, 10_000),
                                          durability: p["durability"].to_s.empty? ? nil : num.("durability", 0).to_i,
                                          supplied: p["supplied"].to_s != "false",
                                          stability: p["stability"].to_s.empty? ? nil : num.("stability", 50),
                                          seconds: num.("seconds", 3600))
        end

        def warfare_audit(ctx, p)
          ctx.require!("admin")
          { "log" => warfare_sys.audit_log(int(p, "limit", 200), faction: p["faction"].to_s.empty? ? nil : p["faction"],
                                                                  war: p["war"].to_s.empty? ? nil : p["war"]) }
        end

        def warfare_admin(ctx, p)
          ctx.require!("admin")
          s = warfare_sys
          raise ValidationError, "Warfare is not enabled." unless s.active?

          by = "Studio:#{ctx.account&.name}"
          action = str(p, "action")
          case action
          when "tick" then s.tick!
          when "end_war"
            w = s.war(str(p, "war")) or raise NotFound, "no war #{p['war']}"
            outcome = str(p, "outcome")
            raise ValidationError, "outcome: #{YamiMUD::Warfare::WAR_OUTCOMES.join(', ')}" unless YamiMUD::Warfare::WAR_OUTCOMES.include?(outcome)

            winner = %w[attackers defenders].include?(p["winner"].to_s) ? p["winner"].to_s : nil
            s.end_war!(w, outcome: outcome, winner: winner, why: "ended in the Studio", by: by)
          when "objective"
            d = s.objective_def(str(p, "objective")) or raise NotFound, "no objective #{p['objective']}"
            st = s.objective_state(d.id)
            owner = p["owner"].to_s
            st["owner"] = owner.empty? || owner == "none" ? nil : (s.faction(owner) || raise(ValidationError, "no faction #{owner}"))["id"]
            state = p["state"].to_s.empty? ? (st["owner"] ? "controlled" : "neutral") : p["state"].to_s
            raise ValidationError, "state: #{YamiMUD::Warfare::OBJECTIVE_STATES.join(', ')}" unless YamiMUD::Warfare::OBJECTIVE_STATES.include?(state)

            st["state"] = state
            st["progress"] = 0.0
            st["durability"] = st["max"] if p["repair"] == true
            s.state_dirty!
            s.audit!(:objective_set, by: by, objective: d.id, owner: st["owner"], state: state)
          when "relation"
            a = s.faction(str(p, "a")) or raise NotFound, "no faction #{p['a']}"
            b = s.faction(str(p, "b")) or raise NotFound, "no faction #{p['b']}"
            st = s.defs.state(str(p, "state")) or raise ValidationError, "no state #{p['state']}"
            raise ValidationError, "a war is declared, not set" if st["war"]

            s.set_state!(a["id"], b["id"], st.id, by: by)
          when "supply"
            f = s.faction(str(p, "faction")) or raise NotFound, "no faction #{p['faction']}"
            kind = str(p, "supply")
            raise ValidationError, "no supply #{kind}" unless s.supply_def(kind)

            amount = Float(p["amount"].to_s, exception: false) or raise ValidationError, "amount must be a number"
            s.add_supplies!(f, kind, amount, why: "studio", by: by)
            s.audit!(:supply_set, by: by, faction: f["id"], supply: kind, amount: amount)
          when "dissolve"
            f = s.faction(str(p, "faction")) or raise NotFound, "no faction #{p['faction']}"
            s.dissolve!(nil, f, why: "dissolved in the Studio by #{ctx.account&.name}")
            s.audit!(:faction_dissolved, by: by, faction: f["id"])
          else raise ValidationError, "action: tick, end_war, objective, relation, supply or dissolve"
          end
          Log.audit("STUDIO warfare #{action} by #{ctx.account&.name}")
          { "ok" => true }
        end
      end
    end
  end
end
