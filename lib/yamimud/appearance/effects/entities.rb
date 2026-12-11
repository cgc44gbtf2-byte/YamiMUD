# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Entity effects (0.25.0): effects of characters, NPCs, mounts,
    # companions, constructs, vehicles and mechs themselves, not only of
    # what they wear. Their roles (which definitions apply), their
    # attachment points (eyes, hooves, a reactor, a hardpoint: from the
    # combat anatomy, appearance features and template attributes, and
    # equipment or component slots), their states (moving, flying,
    # mounted, in combat, injured, ...) and an effect's intensity.
    #
    # Nothing here is a pet, evolution or bonding system: those are an
    # entity's own state (props, flags, transformations, resources) which
    # conditions read, and roles packs can name (effect_role).
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- roles ------------------------------------------------------------------------------------

      # What an entity is, for an effect's `entities`: its kind (character,
      # npc, mount, vehicle, item), its vehicle category (mech, tank,
      # horse, ...), any role flag it has (companion, pet, familiar,
      # summon, construct, ...), "object" for an item that isn't
      # equipment, and what pack hooks say.
      def entity_roles(e)
        key = [@defs.version, e.instance_variable_get(:@flags).hash, e.respond_to?(:proto_id) ? e.proto_id : nil]
        m = e.instance_variable_get(:@fx_roles)
        return m[1] if m && m[0] == key

        roles = build_roles(e)
        e.instance_variable_set(:@fx_roles, [key, roles])
        roles
      end

      def build_roles(e)
        roles = [kind_of(e)]
        vs = @engine.vehicles
        if vs.enabled? && vs.controllable?(e)
          cat = YamiMUD.best_effort("effects: category") { vs.spec(e)&.[]("category") }
          roles << cat.to_s if cat
          roles << "mount" if kind_of(e) == "mount"
        end
        Array(policy("role_flags")).each { |f| roles << f if e.respond_to?(:flag?) && e.flag?(f) }
        roles << "object" if e.is_a?(Item) && !(@engine.gear.enabled? && @engine.gear.gear?(e))
        @defs.hooks.fetch(:effect_roles, {}).each do |name, blk|
          roles << name if YamiMUD.best_effort("effects: role") { blk.call(e, @engine.api) }
        end
        roles.uniq.freeze
      end

      def eligible?(d, e) = d["entities"].nil? || !(Array(d["entities"]) & entity_roles(e)).empty?

      # -- attachment points -------------------------------------------------------------------------

      # {point => :ok | :damaged} an entity has: its combat anatomy's parts
      # and what they cover (lost parts are gone, disabled ones damaged),
      # its appearance features (by part and by feature), its template's
      # attribute parts (eyes, hair), and its equipment or component slots.
      # Empty when nothing is known: then nothing is assumed missing.
      def attachment_points(e)
        pts = {}
        c = @engine.combat
        if c.enabled? && (e.is_a?(Actor) || e.is_a?(Vehicle))
          parts = YamiMUD.best_effort("effects: anatomy") { c.parts_of(e) } || {}
          dis = e.combat_data? ? Array(e.combat_data["disabled"]) : []
          parts.each do |id, p|
            st = dis.include?(id) ? :damaged : :ok
            pts[id] = st
            Array(p["covers"]).each { |cv| pts[cv] ||= st }
          end
        end
        if e.is_a?(Actor) || e.is_a?(Vehicle)
          look = cached_look(e)
          (look.features || {}).each do |part, f|
            fid = f.respond_to?(:id) ? f.id : f.to_s
            next if fid == "none"

            pts[part.to_s] ||= :ok
            pts[fid] ||= :ok
          end
          tv = look.template # (the template as resolved, transformations' included)
          (tv.is_a?(Hash) && tv["attrs"] || {}).each do |aid, spec|
            part = (spec.is_a?(Hash) && spec["part"]) || @defs.attribute(aid)&.[]("part")
            pts[part.to_s] ||= :ok if part
          end
        end
        g = @engine.gear
        if g.enabled? && Gear.holder?(e)
          (YamiMUD.best_effort("effects: slots") { g.slot_keys(e) } || {}).each_key { |k| pts[k.to_s.split(".").first] ||= :ok }
        end
        # (a lost part takes what it covers with it, slots included)
        if c.enabled? && e.combat_data? && !(lost = Array(e.combat_data["lost"])).empty?
          an = YamiMUD.best_effort("effects: anatomy") { c.anatomy_of(e) }
          lost.each do |id|
            pts.delete(id)
            Array(an && an["parts"][id]&.[]("covers")).each { |cv| pts.delete(cv) }
          end
        end
        pts
      end

      # [point, :ok | :damaged | :missing]: the first of the effect's (or
      # the player's chosen) points the entity has, so a list relocates
      # ("eyes", then "face", then "head"). [nil, :ok] without attach, or
      # when the entity's anatomy is unknown.
      def resolve_attach(d, e, pts, custom)
        wanted = Array((custom || {})["attach"] || d["attach"])
        return [nil, :ok] if wanted.empty? || pts.empty?

        wanted.each { |p| (st = pts[p]) && (return [p, st]) }
        [wanted.first, :missing]
      end

      # The id of the template (species) an entity looks like now.
      def template_of(e)
        t = (e.is_a?(Actor) || e.is_a?(Vehicle)) ? cached_look(e).template : nil
        t.is_a?(Hash) ? t["id"].to_s : t&.to_s
      end

      def part_word(e, part)
        return "" unless part

        c = @engine.combat
        name = c.enabled? && (e.is_a?(Actor) || e.is_a?(Vehicle)) ? YamiMUD.best_effort("effects: part") { c.parts_of(e).dig(part, "name") } : nil
        (name || part.to_s.tr("_", " ")).to_s
      end

      # -- states ----------------------------------------------------------------------------------------

      # What an entity is doing and how it is, for effects that show only
      # in some states or read differently in them: idle or moving
      # (walking, running, its movement mode), flying, swimming, mounted
      # or unmounted (anything that carries riders), combat, injured,
      # exhausted, powered, and summoned or dismissed just after either.
      def entity_states(e)
        if (forced = e.instance_variable_get(:@fx_states_preview)) # (a Studio preview's chosen states)
          return forced
        end

        need = fx_uses[:state_names]
        want = ->(*names) { names.any? { |n| need.include?(n) } }
        st = []
        now = wall_now
        moved = e.instance_variable_get(:@fx_moved_at)
        moving = moved && now - moved <= policy("motion_window").to_f
        vs = @engine.vehicles
        ride = vs.enabled? && vs.controllable?(e)
        if moving
          st << "moving"
          mode = ride ? YamiMUD.best_effort("effects: mode") { vs.current_mode(e) }&.to_s : nil
          st << mode if mode
          st << (Array(policy("run_modes")).include?(mode) ? "running" : "walking")
        else
          st << "idle"
        end
        # (only what some definition asks about is worked out)
        if want.("flying", "swimming")
          room = e.respond_to?(:room) ? e.room : nil
          terrain = room && world ? world.env(room)["terrain"].to_s : nil
          medium = ride ? YamiMUD.best_effort("effects: medium") { vs.defs.mode(vs.current_mode(e))&.[]("medium") }.to_s : nil
          st << "flying" if (terrain && Array(policy("flying_terrains")).include?(terrain)) || %w[air space].include?(medium)
          st << "swimming" if (terrain && Array(policy("swimming_terrains")).include?(terrain)) || %w[water underwater].include?(medium)
        end
        if ride
          if want.("mounted", "unmounted")
            riders = YamiMUD.best_effort("effects: riders") { vs.occupants_of(e) } || []
            st << (riders.empty? ? "unmounted" : "mounted")
          end
          st << "powered" if want.("powered") && YamiMUD.best_effort("effects: power") { vs.powered?(e) }
        end
        c = @engine.combat
        st << "combat" if want.("combat") && c.enabled? && (e.is_a?(Actor) || e.is_a?(Vehicle)) && YamiMUD.best_effort("effects: combat") { c.engaged?(e) }
        if e.is_a?(Actor) || e.is_a?(Vehicle)
          v = want.("injured") ? YamiMUD.best_effort("effects: vital") { vital_pct(e) } : nil
          st << "injured" if v && v < policy("injured_below").to_f
          stam = want.("exhausted") ? resource_pct(e, "stamina") : nil
          st << "exhausted" if stam && stam < policy("exhausted_below").to_f
        end
        if (act = e.instance_variable_get(:@fx_last_action)) && now - act[1] <= policy("motion_window").to_f
          st << act[0] if %w[summoned dismissed].include?(act[0])
        end
        st.uniq
      end

      def resource_pct(e, res)
        rpg = @engine.rpg
        cur = YamiMUD.best_effort("effects: resource") { rpg.resource_value(e, res) } or return nil
        max = YamiMUD.best_effort("effects: resource") { rpg.resource_max(e, res) }
        max.to_f.positive? ? cur.to_f / max.to_f * 100 : nil
      end

      def states_ok?(d, states)
        return false if d["states"] && (Array(d["states"]) & states).empty?
        return false if d["not_states"] && !(Array(d["not_states"]) & states).empty?

        true
      end

      # The state an effect's text is chosen for: the first of its
      # state_text keys the entity is in.
      def text_state(d, states)
        (d["state_text"] || {}).each_key { |s| return s if states.include?(s) }
        nil
      end

      # -- intensity -----------------------------------------------------------------------------------

      # 1..10: the effect's `intensity`, raised by `intensity_from` (a
      # score's points, an item's track level, a prop, a resource, or its
      # level across tracks, each step passed adding one), or the player's
      # own choice where customize allows it.
      def effect_intensity(d, e, item, custom, scores = nil)
        lvl = (d["intensity"] || 1).to_i
        if (f = d["intensity_from"])
          v = intensity_value(f, e, item, scores)
          lvl += Array(f["steps"]).count { |s| v.to_f >= s.to_f } if v
        end
        allowed = d.dig("customize", "intensity")
        if allowed && custom && custom["intensity"]
          lo, hi = allowed.is_a?(Array) ? allowed.map(&:to_i) : [1, 10]
          lvl = custom["intensity"].to_i.clamp(lo, hi)
        end
        lvl.clamp(1, 10)
      end

      def intensity_value(f, e, item, scores)
        g = @engine.gear
        case f["from"]
        when "score" then (scores || {})[f["id"].to_s]&.[]("points")
        when "track" then item && g.enabled? ? g.enhancement_level(item, f["id"].to_s) : nil
        when "level" then item ? (Gear::ItemData.get(item)["enh"] || {}).values.sum : nil
        when "prop"
          x = item ? item[f["key"].to_s] : nil
          x = e[f["key"].to_s] if x.nil? && e.respond_to?(:[])
          x.is_a?(Numeric) ? x : nil
        when "resource" then e ? YamiMUD.best_effort("effects: resource") { @engine.rpg.resource_value(e, f["id"].to_s) } : nil
        end
      end

      # The texts for an intensity: the highest stage at or below it.
      def stage_texts(d, intensity)
        st = d["stages"] or return nil
        key = st.keys.map(&:to_i).select { |k| k <= intensity.to_i }.max
        key && st[key.to_s]
      end

      # -- what entity effects depend on -----------------------------------------------------------------

      # Which kinds of dependency the definitions use (per version).
      def fx_uses
        return @fx_uses[1] if @fx_uses && @fx_uses[0] == @defs.version

        defs = @defs.all(:effect).values
        scores = @defs.all(:score).values.select { |sc| sc["entities"] }
        conds = defs.flat_map { |d| [d["when"], d["off_when"], d["observers"], d.dig("unlock", "when")] }.compact
        uses = ->(*keys) { conds.any? { |c| cond_uses?(c, keys) } }
        from = defs.filter_map { |d| d.dig("intensity_from", "from") }
        names = defs.flat_map { |d| Array(d["states"]) + Array(d["not_states"]) + (d["state_text"] || {}).keys }
        names += conds.flat_map { |c| cond_values(c, "motion") }
        u = { states: names.any?, state_names: names.uniq, motion: uses.("motion"),
              attach: defs.any? { |d| d["attach"] },
              props: uses.("entity_prop") || from.include?("prop") || scores.any? { |sc| sc.dig("points", "entity_props") },
              flags: uses.("status", "flag", "role"), states_combat: uses.("status"), vital: uses.("vital"),
              vehicle: uses.("powered", "occupied", "status"),
              resources: from.include?("resource") || scores.any? { |sc| sc.dig("points", "resources") },
              look: uses.("template", "trait", "feature"),
              scores: scores.any?, score_roles: scores.flat_map { |sc| Array(sc["entities"]) }.uniq,
              observer: defs.any? { |d| d["visibility"] == "observer" } }
        u[:entity] = u.values_at(:props, :flags, :vital, :vehicle, :resources, :look).any?
        @fx_uses = [@defs.version, u]
        u
      end

      def cond_uses?(c, keys)
        case c
        when Hash then c.any? { |k, v| keys.include?(k) || cond_uses?(v, keys) }
        when Array then c.any? { |x| cond_uses?(x, keys) }
        else false
        end
      end

      def cond_values(c, key)
        case c
        when Hash then c.flat_map { |k, v| k == key ? Array(v).map(&:to_s) : cond_values(v, key) }
        when Array then c.flat_map { |x| cond_values(x, key) }
        else []
        end
      end

      # What an entity's own effects read beyond its equipment, only what
      # the definitions do read: its props, flags, combat and vehicle
      # state, health, resources, look, parts (when effects attach) and
      # motion (when conditions read it; states otherwise change only what
      # shows, decided when shown).
      def entity_sig(e)
        u = fx_uses
        return nil unless u[:entity] || u[:scores] || u[:attach] || u[:motion]

        out = []
        out << e.instance_variable_get(:@props).hash if u[:props] || u[:scores]
        out << e.instance_variable_get(:@flags).hash if u[:flags] || u[:scores]
        if u[:states_combat] && e.combat_data?
          c = @engine.combat
          out << (c.enabled? ? YamiMUD.best_effort("effects: states") { c.states(e).keys.sort } : nil)
        end
        out << (YamiMUD.best_effort("effects: vital") { vital_pct(e) }.to_f / 5).floor if u[:vital] && (e.is_a?(Actor) || e.is_a?(Vehicle))
        if u[:vehicle]
          vs = @engine.vehicles
          out << (vs.enabled? && vs.controllable?(e) ? YamiMUD.best_effort("effects: vehicle") { [vs.powered?(e), vs.occupants_of(e).size, vs.states(e).keys.sort] } : nil)
        end
        out << @engine.rpg.block(e)&.to_h.hash if u[:resources] && !(u[:score_roles] & entity_roles(e)).empty?
        out << (e.combat_data? ? [e.combat_data["lost"], e.combat_data["disabled"]].hash : nil) if u[:attach]
        out << entity_states(e) if u[:motion]
        out
      end
    end
  end
end
