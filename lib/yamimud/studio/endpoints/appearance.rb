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
      # Equipment effects (0.24.0, docs/EFFECTS.md) are records too
      # (effect_category, appearance_effect, appearance_score); the preview
      # wears items at chosen advancement levels with chosen effects and
      # shows what each observer would see, and effect_preview fills one
      # effect's texts in every display mode.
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
          ["POST", "/api/appearance/preview", :appearance_preview],
          ["POST", "/api/appearance/effect_preview", :appearance_effect_preview],
          ["POST", "/api/appearance/scene_preview", :appearance_scene_preview]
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
        #  light: "lit" | "dim" | "dark", draft: true, name: "Bram", known_as: "the stranger",
        #  equipped: true (what it spawns with), wearing: [{proto, enh, effects, custom, hidden}] too}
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
            # equipped: true wears what the prototype spawns with (a mech's
            # components, an NPC's kit) before anything chosen
            Array(data["equip"]).first(16).each { |ref| wear_preview(target, ref.to_s) } if p["equipped"]
            Array(p["wearing"]).first(16).each { |ref| wear_preview(target, ref.is_a?(Hash) ? ref : ref.to_s) }
            preview_gear_state(target)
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
            preview_result(s, target, name, p, PREVIEW_LIGHT[light], problems).merge("effects" => effects_result(s, target, PREVIEW_LIGHT[light]))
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

        # ref: a prototype id, or {proto, enh: {track => level}, effects:
        # [ids], custom: {effect => {colors, style, text}}, hidden: [ids]}
        # for an advanced, customized item.
        def wear_preview(e, ref)
          spec = ref.is_a?(Hash) ? ref : { "proto" => ref.to_s }
          pid = spec["proto"].to_s
          pr = world.prototype(pid) or raise NotFound, "no prototype #{pid}"
          raise ValidationError, "#{pid} is not an item" unless pr.kind == "item"

          item = pr.instantiate
          e.add_entity(item)
          item.location = e
          g = @engine.gear
          slots = g.enabled? ? g.view(item).slots.first : nil
          YamiMUD::Gear::ItemData.change(item) { |d| d["worn"] = Array(slots).map(&:to_s) } if slots
          if spec["enh"].is_a?(Hash) && g.enabled?
            enh = spec["enh"].first(8).to_h { |k, v| [k.to_s, v.to_i.clamp(0, 10_000)] }
            YamiMUD::Gear::ItemData.change(item) { |d| d["enh"] = enh }
          end
          fx = {}
          fx["add"] = Array(spec["effects"]).first(16).map(&:to_s) if spec["effects"]
          fx["hidden"] = Array(spec["hidden"]).first(16).map(&:to_s) if spec["hidden"]
          if spec["custom"].is_a?(Hash)
            fx["custom"] = spec["custom"].first(16).to_h do |id, c|
              c = c.is_a?(Hash) ? c.slice("colors", "style", "text") : {}
              c["text"] = appearance_sys.clean_custom_text(c["text"]) if c["text"]
              [id.to_s, c]
            end
          end
          item["appearance"] = { "fx" => fx } unless fx.empty?
          g.inventory_changed(e) if g.enabled?
          item
        end

        # Sets and resonance as the equipment system computes them, for
        # combined effects (nothing applied or announced).
        def preview_gear_state(target)
          g = @engine.gear
          return unless g.enabled?

          st = g.state(target)
          worn = g.worn_items(target).keys
          st.sets = g.compute_sets(target, worn).first
          st.resonance = g.compute_resonance(target, worn).first
          st.sets_sig = st.sets.transform_values { |i| [i["thresholds"] || [], i["count"] || 0] }
          st.resonance_sig = st.resonance.transform_values { |i| [i["points"], i["thresholds"]] }
        end

        # The preview's effects: each worn item's (and the wearer's own), the
        # scores, and what an observer would perceive, in every mode.
        def effects_result(s, target, level)
          return nil unless s.effects_on?

          observer = Character.new(id: "c-preview-fx", name: "Observer", account_name: "preview")
          g = @engine.gear
          items = target.items.map do |i|
            v = g.enabled? && g.gear?(i) ? g.view(i) : nil
            { "item" => i.proto_id, "name" => i.name,
              "effects" => s.item_effects(i).map { |a| fx_row(s, a) },
              "scores" => s.item_scores(i, v, target, {}).transform_values { |x| x.slice("points", "thresholds", "effects") },
              "tag" => (t = s.item_tag(i, target)) && ANSI.strip(t) }
          end
          own = s.wearer_effects(target).reject(&:item).map { |a| fx_row(s, a) }
          modes = YamiMUD::Appearance::EFFECT_MODES.to_h do |m|
            observer.appearance_data["fx"] = { "mode" => m }
            look = s.cached_look(target)
            [m, s.effect_sentences(target, observer, look, :look, level).map { |t| YamiMUD::Appearance::Grammar.cap(ANSI.strip(t)) }]
          end
          observer.appearance_data["fx"] = {}
          phrase = level == :full ? s.room_phrase(target, observer, level) : nil
          { "items" => items, "wearer" => own, "seen" => s.effects_payload(target, observer, level), "modes" => modes,
            "room" => phrase && ANSI.strip(phrase) }
        end

        def fx_row(s, a)
          { "id" => a.id, "name" => a.defn.name, "category" => a.defn["category"], "sources" => a.sources, "hidden" => a.hidden,
            "colors" => s.colors_of(a).first, "short" => (t = s.fx_text(a, "short", mode: "text")) && ANSI.strip(t),
            "text" => (t = s.fx_text(a, "worn", mode: "text") || s.fx_text(a, "text", mode: "text")) && ANSI.strip(t) }
        end

        # One effect's texts, filled, in each display mode (with the
        # colours, style or text a player might choose), against the live or
        # the draft definitions; and where it would apply.
        #   {effect: "flames", colors: ["azure"], style: "cold", text: "...", item: "area:sword", draft: true}
        def appearance_effect_preview(ctx, p)
          ctx.require!("build")
          s = appearance_sys
          draft = p["draft"] && ws.geo_draft
          defs = draft ? YamiMUD::Appearance::Registry.build(s.flat_ops, ws.geo_draft.geo.records) : s.defs
          holder = nil
          s.with_defs(defs) do
            d = defs.effect(str(p, "effect")) or raise NotFound, "no appearance effect #{p['effect']}"
            holder = Mobile.new(id: "n-preview-fx", name: "someone", description: "")
            item = p["item"] ? wear_preview(holder, p["item"].is_a?(Hash) ? p["item"] : p["item"].to_s) : nil
            custom = {}
            custom["colors"] = Array(p["colors"]).first(2).map(&:to_s) if p["colors"]
            custom["style"] = p["style"].to_s if p["style"]
            custom["text"] = s.clean_custom_text(p["text"]) if p["text"]
            a = YamiMUD::Appearance::Effects::Active.new(defn: d, item: item, sources: ["preview"], custom: custom)
            pronoun = defs.pronoun_set((p["pronoun"] || "they").to_s)
            texts = YamiMUD::Appearance::EFFECT_MODES.reject { |m| m == "off" }.to_h do |m|
              [m, YamiMUD::Appearance::Effects::TEXT_KEYS.to_h do |k|
                t = s.fx_text(a, k, mode: m, pronoun: pronoun, owner_ref: "Aria's")
                [k, t && %w[short room].include?(k) ? t : t && YamiMUD::Appearance::Grammar.cap(t)] # (fragments stay as they are)
              end.compact]
            end
            active, why = item ? s.effect_reasons(item, d) : [nil, []]
            { "effect" => d.to_h, "texts" => texts, "colors" => s.colors_of(a).first,
              "visibility" => d["visibility"] || defs.effect_category(d["category"])&.[]("visibility") || (YamiMUD::Appearance::Effects.entity_scope?(d) ? "projected" : "transparent"),
              "on_item" => item && { "active" => active, "why" => why, "effects" => s.item_effects(item).map { |x| fx_row(s, x) } },
              "problems" => draft ? s.check_records(ws.geo_draft.geo.records) : [] }
          end
        ensure
          holder&.contents&.dup&.each { |i| holder.remove_entity(i) }
        end

        # Several entities together, as observers would read them (0.25.0):
        # characters, NPCs, companions, mounts (with or without riders),
        # vehicles and mechs, each with its prototype, props, flags,
        # transformations, own effects, kit and states, in a lit, dim or
        # dark room, against live or draft definitions, seen by an observer
        # with chosen senses and flags.
        #   {entities: [{prototype: "motorpool:horse" | character: true, name, props: {}, flags: [], transformations: [],
        #                effects: [], states: ["moving", "running"], powered: true, rides: 0 (index of a mount),
        #                wearing: [{proto, enh, effects, custom}], equipped: true}],
        #    light: "lit", observer: {flags: ["sense_magic"]}, draft: true}
        def appearance_scene_preview(ctx, p)
          ctx.require!("build")
          s = appearance_sys
          draft = p["draft"] && ws.geo_draft
          raise ValidationError, "Appearance is not enabled (and there is no draft to preview)." unless s.active? || draft

          specs = Array(p["entities"])
          raise ValidationError, "one to twelve entities" unless specs.size.between?(1, 12)

          light = p["light"].to_s.empty? ? "lit" : p["light"].to_s
          raise ValidationError, "light is lit, dim or dark" unless PREVIEW_LIGHT.key?(light)

          level = PREVIEW_LIGHT[light]
          defs = draft ? YamiMUD::Appearance::Registry.build(s.flat_ops, ws.geo_draft.geo.records) : s.defs
          built = []
          s.with_defs(defs) do
            specs.each_with_index do |sp, i|
              raise ValidationError, "entity #{i + 1}: an object" unless sp.is_a?(Hash)

              built << scene_entity(s, sp, i)
            end
            observer = Character.new(id: "c-preview-observer", name: "Observer", account_name: "preview")
            ob = p["observer"].is_a?(Hash) ? p["observer"] : {}
            Array(ob["flags"]).first(12).each { |f| observer.set_flag(YamiMUD::Gear.id!(f, "observer flag")) }
            observer.appearance_data["fx"] = { "mode" => ob["mode"].to_s } if YamiMUD::Appearance::EFFECT_MODES.include?(ob["mode"].to_s)
            scene_result(s, built, specs, observer, level)
          end
        ensure
          built&.each { |e, _| e.contents.dup.each { |x| e.remove_entity(x) } }
        end

        def scene_entity(s, sp, i)
          if sp["character"]
            data = {}
            kind = Character
          else
            pr = world.prototype(str(sp, "prototype")) or raise NotFound, "no prototype #{sp['prototype']}"
            raise ValidationError, "#{pr.id} is an item: wear it instead" if pr.kind == "item"

            data = pr.data
            kind = pr.kind == "vehicle" ? Vehicle : Mobile
          end
          name = (sp["name"] || data["name"] || "someone").to_s[0, 60]
          look = data["appearance"].is_a?(Hash) ? data["appearance"] : {}
          e = build_preview_entity(kind, name, data, look)
          e.instance_variable_set(:@id, "#{e.id}-#{i}")
          e.instance_variable_set(:@proto_id, sp["prototype"].to_s) if sp["prototype"] && e.respond_to?(:proto_id)
          Array(data["flags"]).each { |f| e.set_flag(f) }
          (data["props"] || {}).each { |k, v| e[k] = v }
          (sp["props"].is_a?(Hash) ? sp["props"] : {}).first(16).each { |k, v| e[YamiMUD::Gear.id!(k, "prop")] = YamiMUD::Gear.json_value(v, "prop") }
          Array(sp["flags"]).first(16).each { |f| e.set_flag(YamiMUD::Gear.id!(f, "flag")) }
          Array(data["equip"]).first(16).each { |ref| wear_preview(e, ref.to_s) } if sp["equipped"]
          Array(sp["wearing"]).first(16).each { |ref| wear_preview(e, ref.is_a?(Hash) ? ref : ref.to_s) }
          Array(sp["transformations"]).first(4).each_with_index do |id, k|
            d = s.defs.find(:transformation, id.to_s) or raise ValidationError, "no transformation #{id}"
            (e.appearance_data["tf"] ||= []) << { "id" => "pt#{k}", "tf" => d.id, "at" => k }
          end
          fx = {}
          fx["add"] = Array(sp["effects"]).first(12).map(&:to_s) if sp["effects"]
          fx["custom"] = sp["custom"].first(12).to_h { |k, v| [k.to_s, v.is_a?(Hash) ? v.slice("colors", "style", "intensity", "attach") : {}] } if sp["custom"].is_a?(Hash)
          e.appearance_data["fx"] = fx unless fx.empty?
          e.vehicle_data["on"] = true if sp["powered"] && e.respond_to?(:vehicle_data)
          states = Array(sp["states"]).first(8).map { |x| YamiMUD::Gear.id!(x, "state") }
          e.instance_variable_set(:@fx_states_preview, states.empty? ? ["idle"] : states)
          preview_gear_state(e)
          s.bump(e)
          [e, sp]
        end

        def scene_result(s, built, specs, observer, level)
          g = YamiMUD::Appearance::Grammar
          strip = ->(t) { t && ANSI.strip(t.to_s) }
          mounts = {}
          specs.each_with_index { |sp, i| (r = sp["rides"]) && built[r.to_i] && (mounts[i] = built[r.to_i][0]) }
          listing = built.each_with_index.filter_map do |(e, _), i|
            next "(too dark to see anyone)" if level == :none

            name = level == :vague ? g.with_article(s.short(e, observer, vague: true)) : s.display_name(e, observer)
            fx = level == :full ? s.room_phrase(e, observer, level) : nil
            if (m = mounts[i])
              "#{g.cap(name)} is here, riding #{s.display_name(m, observer)}#{fx ? ", #{strip.(fx)}" : ''}."
            else
              "#{g.cap(name)} is here#{fx ? ", #{strip.(fx)}" : ''}."
            end
          end.uniq
          entities = built.each_with_index.map do |(e, _), i|
            fx_phrase = s.wearer_effects(e).find { |a| a.defn["move"] }
            mv = nil
            if fx_phrase && level == :full
              seen = s.visible_effects(e, observer, level: level).find { |x, how| how == :full && x.defn["move"] }&.first
              mv = seen && strip.(s.with_phrase("#{g.cap(s.display_name(e, observer))} arrives from the north#{mounts[i] ? " upon #{s.display_name(mounts[i], observer)}" : ''}.",
                                                s.fx_text(seen, "move", mode: "text", pronoun: s.look_pronoun(e))))
            end
            actions = s.wearer_effects(e).flat_map do |a|
              (a.defn["actions"] || {}).keys + %w[summon dismiss].select { |k| a.defn[k] }
            end.uniq
            { "name" => e.name, "roles" => s.entity_roles(e), "look" => strip.(s.describe(e, observer, level: level)),
              "examine" => strip.(s.describe(e, observer, detail: :examine, level: level)),
              "own" => s.wearer_effects(e).reject(&:item).map { |a| fx_row(s, a).merge("part" => a.part, "part_state" => a.part_state.to_s, "intensity" => a.intensity) },
              "items" => s.wearer_effects(e).select(&:item).map { |a| fx_row(s, a).merge("item" => a.item.name) },
              "scores" => s.entity_scores(e).transform_values { |x| x.slice("points", "thresholds") },
              "states" => s.entity_states(e), "movement" => mv, "actions" => actions,
              "gmcp" => s.effects_payload(e, observer, level) }
          end
          { "light" => level.to_s, "listing" => listing, "entities" => entities }
        end
      end
    end
  end
end
