# frozen_string_literal: true

module YamiMUD
  module Construction
    # The construction system (engine.construction). One responsibility
    # per module:
    #
    #   Store        persistence, indexes, units (all-or-nothing changes), audit
    #   Sites        where something may be built, and for whom
    #   Access       roles, permissions, guests, keys and locks
    #   Rooms        rooms, exits, doors and fixtures made and removed
    #   Projects     planning, materials, money, labour, stages, completion
    #   Structures   durability, repair, upgrades, taking down, abandonment, upkeep
    #   Functions    what structures do; utilities
    #   Integration  movement, doors, items, warfare, sessions, GMCP
    #   Views        what players, GMCP and the Studio see
    #
    # Dormant without definitions (no pack or record declares construction)
    # or with construction.enabled false: no command works, nothing is
    # saved, and every other system behaves exactly as without it.
    class System
      include Store
      include Sites
      include Access
      include Rooms
      include Projects
      include Structures
      include Functions
      include Integration
      include Views

      attr_reader :defs, :engine
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @projects = {}
        @structures = {}
        @state = { "seq" => 0, "pending_text" => {} }
        @audit = []
        reindex!
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["construction.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running == true
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f

      def active!
        raise ValidationError, "Nothing is built in this world." unless active?
      end

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      def tell(c, text)
        c.send_text(text) if c.respond_to?(:send_text)
      end

      # Room flags construction's functions may set (Building::Validator.room_flags).
      def room_flags = @defs.all(:blueprint).values.flat_map { |b| Array(b.dig("functions", "flags")) }.map(&:to_s).uniq

      # -- definitions -----------------------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        @engine.rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = Registry::HOOK_KINDS.to_h { |k| [k, {}] }
        @engine.rpg.ordered_packs(pack_hooks.keys).each { |p| pack_hooks[p].each { |k, v| out[k]&.merge!(v) } }
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}, hooks: merged_hooks(@pack_hooks.except(name))).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}, hooks: merged_hooks).problems
        Registry.build(flat_ops, records, hooks: merged_hooks).problems - base
      end

      def rebuild!
        was = @enabled
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && policy("enabled") != false && !@defs.empty?
        @defs.problems.each { |p| Log.warn("construction: #{p}") }
        Log.info("construction: #{@defs.ids(:blueprint).size} blueprints, #{@defs.ids(:zone).size} zones") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      # -- running ---------------------------------------------------------------------------------

      def start
        stop if @running
        @started = true
        return unless @enabled

        unless @loaded
          load_states!
          @loaded = true
        end
        prune!
        @running = true
        @last_tick = now
        subscribe!
        @engine.scheduler.every(policy("tick").to_f, owner: :construction, name: "construction.tick") { guarded("construction tick") { tick! } }
        structures.each { |st| guarded("construction objective #{st['id']}") { reconcile_objective!(st) if st["objective"] || blueprint_for(st)&.[]("warfare") } } if warfare.active?
      end

      def stop
        @running = false
        @engine.scheduler.cancel_owner(:construction)
        unsubscribe!
      end

      # Rooms a builder (or a property's own remodelling) has taken away
      # are no longer the structure's.
      def prune!
        return unless world

        changed = false
        structures.each do |st|
          gone = Array(st["rooms"]).reject { |rid| world.room(rid) }
          next if gone.empty?

          st["rooms"] -= gone
          (st["room_keys"] || {}).delete_if { |_, rid| gone.include?(rid) }
          st["doors"] = Array(st["doors"]).reject { |rid, _| gone.include?(rid) }
          structure_dirty!(st)
          changed = true
        end
        reindex! if changed
      end

      # Everything that moves with time: projects (hired work, timed
      # stages, completions held up earlier), structures (functions,
      # upkeep, wear), utilities, idle projects and abandonment.
      def tick!
        return unless active?

        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        t = now
        dt = (t - (@last_tick || t)).clamp(0.0, policy("tick").to_f * policy("max_catchup").to_i)
        @last_tick = t
        @ticks = @ticks.to_i + 1
        live_projects.dup.each do |p|
          next unless p["status"] == "active"

          guarded("construction project #{p['id']}") do
            labor_tick!(p, dt)
            advance!(p) unless p["blocked"] && p["retry_at"].to_f > t
          end
        end
        guarded("construction objectives") { objectives_tick! }
        guarded("construction utilities") { utilities_tick!(dt) }
        structures.each do |st|
          bp = blueprint_for(st) or next
          next unless bp["functions"] || bp["maintenance"] || bp["tax"] || bp["decay"]

          guarded("construction structure #{st['id']}") do
            functions_tick!(st, bp, dt)
            charges_tick!(st, bp) if bp["maintenance"] || bp["tax"]
            decay_tick!(st, bp) if bp["decay"]
          end
        end
        if t >= @slow_at.to_f # (every ten minutes)
          @slow_at = t + 600
          guarded("construction idle projects") { idle_projects_tick! }
          guarded("construction abandonment") { abandonment_tick! }
          guarded("construction prune") { prune! }
        end
        @last_tick_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(3)
      end

      # -- staff -----------------------------------------------------------------------------------

      # (a String names the Studio or a script, which has checked for itself)
      def staff!(c)
        raise ValidationError, "That is for staff." unless c.is_a?(String) || staff?(c)
      end

      def admin_protect!(by, st, on)
        staff!(by)
        on ? st["protected"] = true : st.delete("protected")
        structure_dirty!(st)
        audit!(:structure_protected, by: by, structure: st["id"], protected: on ? true : false)
        # (1.0.9) so content can tell its own protection from staff's
        publish(:construction_protection_changed, structure: st["id"], protected: on ? true : false, by: by)
        on
      end

      def admin_set_durability!(by, st, value)
        staff!(by)
        st["durability"] = value.to_i.clamp(0, st["max"].to_i)
        was = st["state"]
        st["state"] = "standing" if was == "ruined" && st["durability"].positive?
        update_state!(st)
        if st["state"] == "ruined" && was != "ruined"
          suspend_functions!(st)
        elsif working?(st) && !st["functions_on"]
          apply_functions!(st)
        end
        structure_dirty!(st)
        sync_objective!(st)
        audit!(:structure_durability, by: by, structure: st["id"], durability: st["durability"])
        st["durability"]
      end

      def admin_owner!(by, st, ref)
        staff!(by)
        raise ValidationError, "#{st['name']} stands on a property: change the property's owners." if property_of(st)
        raise ValidationError, "An owner is c:<id>, faction:<id>, org:<name>, biz:<id> or gov:<id>." unless OWNER_KINDS.include?(ref.to_s.split(":").first)

        change_owner!(st, ref.to_s, by: by, how: "admin")
      end

      def admin_remove!(by, st)
        staff!(by)
        st.delete("protected")
        dismantle!(nil, st, why: "removed by #{by.respond_to?(:name) ? by.name : by}")
        audit!(:structure_removed, by: by, structure: st["id"])
        true
      end

      def admin_complete!(by, p)
        staff!(by)
        raise ValidationError, "#{p['name']} is #{p['status']}." unless live_project?(p)

        if p["status"] == "planned"
          p["status"] = "active"
          p["started"] = now.round
          current_stage(p)["started"] = now.round
        end
        p["stages"][p["stage"].to_i..].each do |s|
          s["delivered"] = (s["materials"] || {}).dup
          s["cost"] = nil
          s["worked"] = s["work"].to_f
          s["seconds"] = 0
        end
        p["forced"] = true # (staff answer for it: the planner's authority is not asked again)
        audit!(:project_forced, by: by, project: p["id"])
        advance!(p)
        p
      end

      # Staff: validation of what is in force (definitions and live state).
      def validate
        out = @defs.problems.map { |p| { "level" => "error", "text" => p } }
        @defs.all(:blueprint).each_value do |b|
          refs = Registry.stages_of(b).flat_map { |s| (s["materials"] || {}).keys + Array(s["tools"]).reject { |t| t.start_with?("tag:") } }
          refs += (b.dig("repair", "materials") || {}).keys + Array(b["fixtures"]) + Array(b["rooms"]).flat_map { |r| Array(r["fixtures"]) }
          refs << b.dig("functions", "production", "item") if b.dig("functions", "production")
          refs << b.dig("functions", "housing", "proto") if b.dig("functions", "housing")
          refs.compact.uniq.each { |ref| out << { "level" => "error", "text" => "construction_blueprint #{b.id}: no prototype #{ref}" } unless world&.prototype(ref) }
          out << { "level" => "warning", "text" => "construction_blueprint #{b.id}: no zone or property type takes its category" } if b["category"] && @defs.all(:zone).values.none? { |z| Array(z["categories"]).empty? || Array(z["categories"]).include?(b["category"]) } && Array(b.dig("ownership", "on") || PLACES) == ["wilderness"]
        end
        @defs.all(:zone).each_value do |z|
          Array(z["rooms"]).each { |r| out << { "level" => "warning", "text" => "construction_zone #{z.id}: no room #{r}" } unless world&.room(r) }
          Array(z["areas"]).each { |a| out << { "level" => "warning", "text" => "construction_zone #{z.id}: no area #{a}" } unless world&.areas&.key?(a.to_s) }
        end
        @defs.all(:worker).each_value { |w| out << { "level" => "error", "text" => "construction_worker #{w.id}: no prototype #{w['item']}" } if w["item"] && !world&.prototype(w["item"]) }
        out << { "level" => "warning", "text" => "construction_policy: no key prototype (structures have no keys)" } if policy("key").nil? && !@defs.empty?
        out << { "level" => "error", "text" => "construction_policy: key prototype #{policy('key')} doesn't exist" } if policy("key") && !world&.prototype(policy("key"))
        structures.each do |st|
          out << { "level" => "error", "text" => "#{st['id']} (#{st['name']}): blueprint #{st['blueprint']} is not defined" } unless blueprint_for(st)
          out << { "level" => "error", "text" => "#{st['id']} (#{st['name']}): its site #{st['site']} doesn't exist" } unless site_of(st)
          Array(st["rooms"]).each { |rid| out << { "level" => "error", "text" => "#{st['id']} (#{st['name']}): room #{rid} doesn't exist" } unless world&.room(rid) }
          Array(st["exits"]).each do |rid, d|
            out << { "level" => "warning", "text" => "#{st['id']} (#{st['name']}): its way #{d} from #{rid} is gone" } unless world&.room(rid)&.exits&.key?(d)
          end
          out << { "level" => "warning", "text" => "#{st['id']} (#{st['name']}): property #{st['property']} doesn't exist" } if st["property"] && props.active? && !props.estate(st["property"])
        end
        live_projects.each do |p|
          out << { "level" => "warning", "text" => "#{p['id']} (#{p['name']}): held up: #{p['blocked']}" } if p["blocked"]
          out << { "level" => "error", "text" => "#{p['id']} (#{p['name']}): blueprint #{p['blueprint']} is not defined" } unless @defs.blueprint(p["blueprint"])
        end
        out
      end

      # The Studio's preview: the rooms and exits a blueprint would make,
      # and what it costs in all (nothing changes).
      def preview(blueprint_id)
        bp = @defs.blueprint(blueprint_id) or raise ValidationError, "There is no blueprint #{blueprint_id}."
        rooms = Array(bp["rooms"])
        entrance = (bp["entrance"] || rooms.first&.[]("key")).to_s
        at = { entrance => [0, 0, 0] }
        queue = [entrance]
        until queue.empty?
          k = queue.shift
          r = rooms.find { |x| x["key"] == k } or next
          (r["exits"] || {}).each do |d, to|
            t = to.is_a?(Hash) ? to["to"].to_s : to.to_s
            v = Sites::VECTORS[Directions.normalize(d.to_s)] or next
            next if at[t]

            at[t] = at[k].zip(v).map(&:sum)
            queue << t
          end
        end
        total = Hash.new(0)
        stages = Registry.stages_of(bp)
        stages.each { |s| (s["materials"] || {}).each { |ref, n| total[ref] += n.to_i } }
        { "blueprint" => bp.id, "name" => bp.name, "kind" => bp["kind"], "entrance" => entrance,
          "rooms" => rooms.map { |r| { "key" => r["key"], "name" => r["name"], "coords" => at[r["key"]], "function" => r["function"], "restricted" => r["restricted"], "exits" => (r["exits"] || {}).transform_values { |t| t.is_a?(Hash) ? t["to"] : t } } },
          "materials" => total.to_h { |ref, n| [ref, { "count" => n, "name" => proto_name(ref), "exists" => !world&.prototype(ref).nil? }] },
          "money" => stages.sum { |s| (s.dig("cost", "amount") || 0).to_f }, "work" => stages.sum { |s| s["work"].to_f },
          "seconds" => stages.sum { |s| s["seconds"].to_f }, "stages" => stages.size,
          "upgrades" => Array(bp["upgrades"]), "upgrade_path" => upgrade_path(bp) }
      end

      def upgrade_path(bp, seen = {})
        return [] if seen[bp.id]

        seen[bp.id] = true
        Array(bp["upgrades"]).filter_map { |id| (u = @defs.blueprint(id)) && { "id" => u.id, "name" => u.name, "then" => upgrade_path(u, seen) } }
      end
    end
  end
end
