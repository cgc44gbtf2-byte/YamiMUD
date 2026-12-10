# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Appearance tab (public/studio/studio.js, viewAppearance).
      #
      # Designer: attributes, templates, body features, disguises,
      # transformations, modifications, visible conditions and the policy,
      # as global records edited through the geography draft (drafts,
      # revisions, publishing and rollback as for every other record type).
      # Prototypes carry their "appearance" (NPCs, mounts, vehicles and
      # mechs, worn items) and are edited through the prototype field of the
      # same name (area drafts).
      #
      # Preview: the descriptions a prototype, or unsaved data, would get,
      # wearing chosen items, disguised or transformed, in a lit, dim or dark
      # room, from a stranger's, an acquaintance's and a discerning
      # acquaintance's point of view, against the live or the draft
      # definitions. Built from throwaway objects that are never put in the
      # world: nothing is spawned, saved or announced.
      module Appearance
        ROUTES = [
          ["GET", "/api/appearance/defs", :appearance_defs],
          ["POST", "/api/appearance/preview", :appearance_preview]
        ].freeze

        PREVIEW_LIGHT = { "lit" => :full, "dim" => :vague, "dark" => :none }.freeze

        def appearance_sys = @engine.appearance

        def appearance_defs(ctx, _p)
          ctx.require!("build")
          s = appearance_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "can_edit_prototypes" => ctx.can?("build"),
                  "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Appearance::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Appearance::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "proto_keys" => YamiMUD::Appearance::PROTO_KEYS, "prototypes" => appearance_prototypes }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Appearance::Registry.build(s.flat_ops, draft.geo.records)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # Prototypes with an appearance, and every NPC, vehicle and wearable
        # item (they can be given one), by role.
        def appearance_prototypes
          g = @engine.gear
          world.prototype_ids.filter_map do |id|
            pr = world.prototype(id)
            look = pr.data["appearance"]
            role = if pr.kind == "vehicle" then "vehicle"
                   elsif pr.kind == "npc" then pr.data["vehicle"].is_a?(Hash) ? "mount" : "npc"
                   elsif pr.data.dig("gear", "slots") || (g.enabled? && pr.data["gear"].is_a?(Hash)) || look.is_a?(Hash) then "item"
                   end
            next unless role

            { "id" => id, "name" => pr.name, "kind" => pr.kind, "role" => role, "has_appearance" => look.is_a?(Hash),
              "template" => look.is_a?(Hash) ? look["template"] : nil, "appearance" => look }
          end.first(3000)
        end

        # {prototype: "area:key" | data: {...prototype data...},
        #  appearance: {...unsaved changes, merged over the prototype's...},
        #  wearing: ["area:coat", ...], disguises: ["mask"], transformations: ["werewolf"],
        #  light: "lit" | "dim" | "dark", draft: true, name: "Bram", known_as: "the stranger"}
        def appearance_preview(ctx, p)
          ctx.require!("build")
          s = appearance_sys
          draft = p["draft"] && ws.geo_draft
          raise ValidationError, "Appearance is not enabled (and there is no draft to preview)." unless s.active? || draft

          data = if p["data"].is_a?(Hash)
                   p["data"]
                 else
                   pr = world.prototype(str(p, "prototype")) or raise NotFound, "no prototype #{p['prototype']}"
                   pr.data
                 end
          look = data["appearance"].is_a?(Hash) ? data["appearance"] : {}
          look = look.merge(p["appearance"]) if p["appearance"].is_a?(Hash) # (unsaved changes)
          look = YamiMUD::Appearance.check_proto!(look) unless look.empty?
          light = p["light"].to_s.empty? ? "lit" : p["light"].to_s
          raise ValidationError, "light is lit, dim or dark" unless PREVIEW_LIGHT.key?(light)

          defs = draft ? YamiMUD::Appearance::Registry.build(s.flat_ops, ws.geo_draft.geo.records) : s.defs
          pkind = p["prototype"] ? world.prototype(p["prototype"].to_s)&.kind : (data["kind"] || "npc").to_s
          kind = p["character"] ? Character : (pkind == "vehicle" ? Vehicle : Mobile)
          name = (p["name"] || data["name"] || "someone").to_s[0, 60]
          target = nil
          s.with_defs(defs) do
            target = build_preview_entity(kind, name, data, look)
            Array(p["wearing"]).first(16).each { |ref| wear_preview(target, ref.to_s) }
            problems = preview_problems(s, target, look)
            Array(p["disguises"]).first(4).each_with_index do |id, i|
              d = defs.find(:disguise, id.to_s) or raise ValidationError, "no disguise #{id}"
              (target.appearance_data["dg"] ||= []) << { "id" => "pv#{i}", "dg" => d.id, "src" => "preview" }
            end
            Array(p["transformations"]).first(4).each_with_index do |id, i|
              d = defs.find(:transformation, id.to_s) or raise ValidationError, "no transformation #{id}"
              (target.appearance_data["tf"] ||= []) << { "id" => "pt#{i}", "tf" => d.id, "at" => i }
            end
            s.bump(target)
            preview_result(s, target, name, p, PREVIEW_LIGHT[light], problems)
          end
        ensure
          target&.contents&.dup&.each { |i| target.remove_entity(i) } # (throwaway: nothing outlives the request)
        end

        def preview_problems(s, target, look)
          out = []
          tmpl = s.base_template(target)
          out << "no appearance template applies (set a template, or the policy's default for this kind)" unless tmpl
          if tmpl && look["attributes"].is_a?(Hash)
            look["attributes"].each do |aid, v|
              s.validate!(target, { aid => v }, tmpl)
            rescue ValidationError => e
              out << "#{aid}: #{e.message}"
            end
            begin
              s.validate!(target, {}, tmpl)
            rescue ValidationError => e
              out << e.message
            end
          end
          out.uniq
        end

        def preview_result(s, target, name, p, level, problems)
          g = YamiMUD::Appearance::Grammar
          stranger = Character.new(id: "c-preview-observer", name: "Observer", account_name: "preview")
          persona = s.persona(target)
          fooled = Character.new(id: "c-preview-friend", name: "Friend", account_name: "preview")
          fooled.appearance_data["known"] = { target.id => { "n" => (p["known_as"] || name).to_s[0, 40], "how" => "introduced" } }
          discerning = Character.new(id: "c-preview-friend2", name: "Friend", account_name: "preview")
          discerning.appearance_data["known"] = fooled.appearance_data["known"].dup
          discerning.appearance_data["dt"] = { persona.key => 1 } if persona.instance
          strip = ->(t) { t.nil? ? "(nothing can be seen)" : ANSI.strip(t.to_s) }
          name_as = lambda do |o|
            next "someone" if level == :none
            next g.with_article(s.short(target, o, vague: true)) if level == :vague

            s.name_for(target, o)
          end
          cov = s.cached_coverage(target)
          {
            "short" => g.with_article(s.short(target)), "vague" => g.with_article(s.short(target, stranger, vague: true)),
            "light" => level.to_s, "disguised" => !persona.instance.nil?, "problems" => problems,
            "room" => { "stranger" => room_text(name_as.(stranger), level), "acquaintance" => room_text(name_as.(fooled), level),
                        "discerning" => room_text(name_as.(discerning), level) },
            "look" => strip.(s.describe(target, stranger, level: level)),
            "examine" => strip.(s.describe(target, stranger, detail: :examine, level: level)),
            "acquaintance" => strip.(s.describe(target, fooled, level: level)),
            "discerning" => strip.(s.describe(target, discerning, level: level)),
            "equipment" => cov.items.map do |w|
              { "item" => w.item.proto_id, "worn" => ANSI.strip(s.worn_text(w.item, w.look)), "layer" => s.layer_name(w.layer),
                "covers" => w.covers, "visible" => w.visible }
            end,
            "covered" => cov.covered.to_a.sort
          }
        end

        def room_text(name, level) = level == :none ? "(too dark to see anyone)" : "#{YamiMUD::Appearance::Grammar.cap(name)} is here."

        def build_preview_entity(kind, name, data, look)
          e = if kind == Vehicle
                Vehicle.new(id: "v-preview", name: name, description: data["description"].to_s)
              elsif kind == Character
                Character.new(id: "c-preview", name: name, account_name: "preview")
              else
                Mobile.new(id: "n-preview", name: name, description: data["description"].to_s, keywords: data["keywords"])
              end
          ad = {}
          ad["t"] = look["template"] if look["template"]
          ad["a"] = look["attributes"] if look["attributes"].is_a?(Hash)
          ad["f"] = look["features"] if look["features"].is_a?(Hash)
          ad["sd"] = look["short"] if look["short"]
          ad["d"] = look["description"] if look["description"]
          ad["m"] = look["mode"] if look["mode"]
          ad["enclosure"] = look["enclosure"] if look["enclosure"]
          e.appearance_data = ad
          e
        end

        def wear_preview(e, ref)
          pr = world.prototype(ref) or raise NotFound, "no prototype #{ref}"
          raise ValidationError, "#{ref} is not an item" unless pr.kind == "item"

          item = pr.instantiate
          e.add_entity(item)
          item.location = e
          g = @engine.gear
          slots = g.enabled? ? g.view(item).slots.first : nil
          YamiMUD::Gear::ItemData.change(item) { |d| d["worn"] = Array(slots).map(&:to_s) } if slots
          g.inventory_changed(e) if g.enabled?
        end
      end
    end
  end
end
