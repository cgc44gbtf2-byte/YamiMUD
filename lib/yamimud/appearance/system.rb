# frozen_string_literal: true

module YamiMUD
  module Appearance
    # engine.appearance: appearance, descriptions, identity and recognition.
    # Dormant (everyone shown by name, descriptions as before 0.22.0) until a
    # content pack declares appearance definitions. See docs/APPEARANCE.md.
    #
    # Responsibilities live in separate modules: Profile (data and
    # validation), Coverage (equipment), Visibility (observers), Physical
    # (conditions), Identity (personas, names, recognition), Renderer
    # (descriptions), Disguise, Transforms, Modifications and Protocol
    # (GMCP). This class wires them to the engine: definitions, events,
    # transactions and the description cache.
    class System
      include Profile
      include Coverage
      include Visibility
      include Physical
      include Identity
      include Renderer
      include Disguise
      include Transforms
      include Modifications
      include Protocol
      include Effects

      attr_reader :defs, :stats, :engine
      attr_writer :rng

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @stats = Hash.new(0)
        @detections = {}
        @cache = {}
        @seq = 0
        @secret = SecureRandom.hex(16)
      end

      def world = @engine.world
      def config(key, default = nil) = @engine.config["appearance.#{key}"].then { |v| v.nil? ? default : v }
      def active? = @enabled
      def enabled? = @enabled
      def policy(key) = @defs.policy[key.to_s]
      def wall_now = @engine.rpg.now.to_f
      def rng = (@rng ||= Random.new)

      # -- definitions -------------------------------------------------------------------------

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
        out = PackDSL::HOOK_KINDS.to_h { |k| [k, []] }.merge(conditions: {}, effect_conditions: {}, effect_roles: {})
        @engine.rpg.ordered_packs(pack_hooks.keys).each do |p|
          pack_hooks[p].each { |k, v| v.is_a?(Hash) ? out[k].merge!(v) : out[k].concat(v) }
        end
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}).problems
        Registry.build(flat_ops, records).problems - base
      end

      def rebuild!
        was = @defs
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && @pack_ops.any? { |_, ops| !ops.empty? } && !@defs.empty?
        @defs.problems.each { |p| Log.warn("appearance: #{p}") }
        unless @defs.empty? && was.empty?
          Log.info("appearance: #{@defs.ids(:attribute).size} attributes, #{@defs.ids(:template).size} templates, " \
                   "#{@defs.ids(:disguise).size} disguises, #{@defs.ids(:transformation).size} transformations " \
                   "(#{policy('recognition')} recognition)")
        end
        @cache.clear
        @detections.clear
        start if @started && world # (turned on or off by a pack or the Studio)
        @defs
      end

      def definitions_changed! = rebuild!

      # -- lifecycle -----------------------------------------------------------------------------

      def start
        @engine.scheduler.cancel_owner(:appearance)
        @engine.scheduler.cancel_owner(:appearance_fx) # (set again below, one per entity)
        @engine.events.unsubscribe_owner(:appearance)
        @started = true
        world.appearance = self if world.respond_to?(:appearance=)
        return unless active?

        ev = @engine.events
        ev.subscribe(:item_equipped, owner: :appearance) { |e| worn_changed(e[:actor], e[:item], true) }
        ev.subscribe(:item_unequipped, owner: :appearance) { |e| worn_changed(e[:actor], e[:item], false) }
        ev.subscribe(:character_login, owner: :appearance) do |e|
          c = e[:character]
          (at = next_expiry(c)) && schedule_expiry(c, at)
          schedule_all_fx_expiries([c]) # (their effects as they are, and timers for what is temporary)
          send_self(c)
          send_occupants(c)
        end
        ev.subscribe(:character_logout, owner: :appearance) do |e|
          @occupants_sent&.delete(e[:character])
          @occupants_due&.delete(e[:character])
        end
        ev.subscribe(:actor_entered, owner: :appearance) do |e|
          sighted!(e[:actor])
          send_occupants(e[:actor]) if e[:actor].is_a?(Character)
          refresh_watchers(e[:room])
        end
        ev.subscribe(:actor_left, owner: :appearance) { |e| refresh_watchers(e[:room]) }
        # equipment effects that depend on where someone is, the hour, the
        # weather or a world condition; unlocks earned by advancement
        ev.subscribe(:actor_entered, owner: :appearance) { |e| fx_check(e[:actor]) if env_dependent? }
        %i[time_phase weather_changed condition_changed].each { |n| ev.subscribe(n, owner: :appearance) { fx_env_changed } }
        ev.subscribe(:equipment_advanced, owner: :appearance) { |e| fx_advanced(e[:actor], e[:track], e[:level]) }
        # (1.0.12) an achievement's rewards (a flag an effect's unlock waits
        # for) are given before it is announced: what they unlock, at once
        ev.subscribe(:achievement_earned, owner: :appearance) { |e| fx_check(e[:character]) if e[:character] }
        ev.subscribe(:entity_destroyed, owner: :appearance) { |e| fx_timer_cancel(e[:entity]) }
        # (0.25.0) movement states and action flourishes: through the
        # movement, combat and vehicle events; summon and dismiss are
        # events a pet or summoning system publishes (entity_summoned,
        # entity_dismissed, with `entity`)
        ev.subscribe(:actor_entered, owner: :appearance) { |e| fx_moved(e[:actor]) }
        ev.subscribe(:vehicle_moved, owner: :appearance) { |e| fx_moved(e[:vehicle]) }
        ev.subscribe(:combat_action_completed, owner: :appearance) { |e| (a = e[:act]) && effect_action(e[:actor], a.defn.id) }
        ev.subscribe(:vehicle_mode_changed, owner: :appearance) { |e| effect_action(e[:vehicle], "mode_#{e[:mode]}") }
        ev.subscribe(:vehicle_powered, owner: :appearance) { |e| effect_action(e[:vehicle], e[:on] ? "power_on" : "power_off") }
        ev.subscribe(:vehicle_state_changed, owner: :appearance) { |e| e[:active] && effect_action(e[:vehicle], "state_#{e[:state]}") }
        ev.subscribe(:entity_summoned, owner: :appearance) { |e| effect_action(e[:entity], "summon") }
        ev.subscribe(:entity_dismissed, owner: :appearance) { |e| effect_action(e[:entity], "dismiss") }
        schedule_all_expiries
        schedule_all_fx_expiries
      end

      def worn_changed(actor, item, on)
        bump(actor)
        actor.instance_variable_set(:@appearance_look, nil)
        look = item_look(item)
        witnessed(actor, witnesses(actor)) if on # (they watched the mask or the helmet go on)
        if look["disguise"] && @defs.disguise(look["disguise"])
          emit(on ? :disguise_applied : :disguise_removed, entity: actor, disguise: look["disguise"], source: "item", item: item)
        end
        emit(:equipment_visibility_changed, entity: actor, item: item, worn: on)
        refresh_watchers(actor.room) if actor.room
      end

      # -- changes, transactions, events ------------------------------------------------------------

      # Changes an entity's appearance data in the block. Inside an economy
      # unit (a paid service) the data is put back if the unit fails, and
      # events wait for it to succeed.
      def change(e, quiet: false, event: :appearance_changed, **info)
        eco = @engine.economy
        d = e.appearance_data
        if eco.in_unit?
          eco.guard(d)
          eco.on_rollback { touched(e) }
        end
        yield d
        d["v"] = Profile::FORMAT
        touched(e)
        emit(event, entity: e, **info) if event && !quiet
        fx_check(e) if effects_on? && (e.is_a?(Actor) || e.is_a?(Vehicle)) # (a transformation can turn an effect on)
        d
      end

      def touched(e)
        bump(e)
        e.instance_variable_set(:@appearance_look, nil)
        e.touch!
      end

      def emit(name, **payload)
        return unless name

        eco = @engine.economy
        if eco.in_unit?
          eco.after_commit { publish_named(name, payload) }
        else
          publish_named(name, payload)
        end
      end

      # equipment_effect_* events are published as appearance_effect_*
      # too (0.25.0), naming the entity: an item's holder, or the entity.
      def publish_named(name, payload)
        @engine.events.publish(name, payload)
        return unless name.to_s.start_with?("equipment_effect_")

        ent = payload[:entity] || (payload[:item] && @engine.gear.enabled? ? @engine.gear.carrier_of(payload[:item]) : nil)
        @engine.events.publish(:"appearance_effect_#{name.to_s.delete_prefix('equipment_effect_')}", payload.merge(entity: ent))
      end

      def tell(e, text)
        return unless text && e.respond_to?(:send_text)

        eco = @engine.economy
        eco.in_unit? ? eco.after_commit { e.send_text(text) } : e.send_text(text)
      end

      # Descriptions cached per observer and everything they depend on (the
      # signature: the observer is part of it, so one observer's text is
      # never another's).
      def cached(_e, _observer, sig)
        return yield unless policy("cache")

        hit = @cache[sig]
        if hit
          @stats[:cache_hits] += 1
          return hit
        end
        @stats[:cache_misses] += 1
        v = yield
        max = policy("cache_size").to_i
        @cache.shift while max.positive? && @cache.size >= max
        @cache[sig] = v if max.positive?
        v
      end

      # -- the API commands and content packs use -----------------------------------------------------

      # Sets attributes of `target` (as `actor`, with `role`), checking who
      # may change each one and the template's rules.
      def set_attributes(actor, target, changes, role: nil)
        tmpl = base_template(target) or raise ValidationError, "There is no appearance template for this."
        changes.each_key do |aid|
          spec = tmpl["attrs"][aid.to_s] or raise ValidationError, "#{aid.to_s.tr('_', ' ').capitalize} doesn't apply here."
          next if may_edit?(actor, target, spec, role)

          raise ValidationError, case spec["editable"]
                                 when "creation" then "Your #{(spec['name'] || aid.to_s.tr('_', ' ')).downcase} was settled when you were made; it can only be changed in the world."
                                 else "Your #{(spec['name'] || aid.to_s.tr('_', ' ')).downcase} can't be changed like that."
                                 end
        end
        clean = validate!(target, changes, tmpl)
        staff = !actor.equal?(target)
        change(target, by: actor, attributes: clean.keys) do |d|
          a = (d["a"] ||= {})
          clean.each { |k, v| v.nil? ? a.delete(k) : a[k] = v }
        end
        Log.audit("APPEARANCE #{actor.name} set #{clean.keys.join(',')} of #{target.name} (#{target.id})") if staff
        clean
      end

      def set_template(target, id, by: nil)
        t = @defs.template_view(id) || (d = @defs.find(:template, id)) && @defs.template_view(d.id) or raise ValidationError, "There is no such template."
        change(target, by: by, template: t["id"]) { |d| d["t"] = t["id"] }
        t["id"]
      end

      def set_description(target, text, by: nil, short: false)
        max = short ? 80 : policy("max_custom").to_i
        clean = text.nil? || text.to_s.strip.empty? ? nil : clean_long(text, max)
        change(target, event: :description_changed, by: by, short: short) do |d|
          key = short ? "sd" : "d"
          clean ? d[key] = clean : d.delete(key)
        end
        clean
      end

      def set_mode(target, mode, by: nil)
        raise ValidationError, "Modes: generated, custom, hybrid." unless %w[generated custom hybrid].include?(mode.to_s)

        change(target, event: :description_changed, by: by, mode: mode.to_s) { |d| d["m"] = mode.to_s }
      end

      # Long text keeps line breaks and colour codes but no links, markers
      # or control characters.
      def clean_long(text, max)
        s = ANSI.escape_links(text.to_s).delete(MARK_CHARS).gsub(/[\u0000-\u0009\u000b-\u001f\u007f]/, " ").strip
        raise ValidationError, "That is too long (at most #{max} characters)." if s.length > max

        s
      end

      def lock!(target) = change(target, quiet: true) { |d| d["locked"] = true }

      # A worn item's cosmetic state: open or closed, dyed colours.
      def set_item_look(item, key, value, by: nil)
        raise ValidationError, "Only colours, closed and adjective can be changed." unless %w[closed colors adjective worn].include?(key.to_s)

        eco = @engine.economy
        old = item["appearance"]
        eco.on_rollback { old.nil? ? item.delete_prop("appearance") : item["appearance"] = old } if eco.in_unit?
        h = (old.is_a?(Hash) ? old.dup : {})
        value.nil? ? h.delete(key.to_s) : h[key.to_s] = value
        h.empty? ? item.delete_prop("appearance") : item["appearance"] = h
        item.gear_changed! if item.respond_to?(:gear_changed!)
        holder = @engine.gear.carrier_of(item)
        if holder
          bump(holder)
          emit(:equipment_visibility_changed, entity: holder, item: item, by: by)
          refresh_watchers(holder.room) if holder.room
          fx_check(holder) if effects_on? # (dyed or closed: an effect may depend on it)
        end
        item
      end

      # Renders with other definitions (the Studio's draft preview); the
      # caches key on the definitions' version, so nothing mixes.
      def with_defs(defs)
        was = @defs
        prev = @previewing
        @defs = defs
        @previewing = true
        yield
      ensure
        @defs = was
        @previewing = prev
      end

      def to_h
        { "enabled" => active?, "recognition" => policy("recognition"), "stats" => @stats.dup, "cache" => @cache.size,
          "problems" => @defs.problems }
      end
    end
  end
end
