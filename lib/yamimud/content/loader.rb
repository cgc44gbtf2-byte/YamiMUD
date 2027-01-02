# frozen_string_literal: true

module YamiMUD
  module Content
    # Finds, evaluates, registers, unloads and hot-reloads content packs.
    #
    # Layout of a pack:
    #   content/<pack>/pack.rb        - entry point (DSL)
    #   content/<pack>/*.rb           - optional files pulled in with include_file
    #   content/<pack>/world/*.json   - optional seed areas, copied into the data
    #                                   directory the first time they are seen
    class Loader
      NAME_PATTERN = /\A[a-z][a-z0-9_]{0,31}\z/
      SEEDED_FILE = "world/seeded.json"

      attr_reader :loaded

      # Areas the last seeding brought into the world: {key => pack}.
      def newly_seeded = @newly_seeded || {}

      # The content pack whose seed files define an area (nil for
      # areas builders made): the context in which names resolve
      # (Content::Names).
      def area_pack(key) = key && (@area_packs || {})[key.to_s]
      def area_packs = (@area_packs || {}).dup

      def initialize(engine)
        @engine = engine
        @loaded = {}
      end

      def content_dir = @engine.config.path_for("game.content_dir")

      def pack_dir(name)
        raise ContentError, "invalid content pack name #{name.inspect}" unless NAME_PATTERN.match?(name.to_s)

        base = File.realpath(content_dir)
        dir = File.join(base, name)
        raise ContentError, "content pack #{name} not found in #{base}" unless File.file?(File.join(dir, "pack.rb"))

        real = File.realpath(dir)
        raise ContentError, "content pack #{name} resolves outside the content directory" unless real.start_with?("#{base}/")

        real
      rescue Errno::ENOENT
        raise ContentError, "content directory #{content_dir} does not exist"
      end

      def load_all(names, strict: false)
        names.each do |name|
          load_pack(name)
        rescue StandardError, ScriptError => e
          incident = Log.exception(e, "loading content pack #{name}")
          raise ContentError, "content pack #{name} failed to load: #{e.message} (incident #{incident})" if strict

          Log.error("content pack #{name} skipped")
        end
      end

      def load_pack(name)
        ctx = build(name)
        validate!(ctx)
        begin
          apply(ctx)
        rescue StandardError, ScriptError
          unload(name)
          raise
        end
        @loaded[name] = ctx
        Log.info("content pack #{name} loaded: #{ctx.definitions.size} definitions, #{ctx.commands.size} commands")
        ctx
      end

      # Transactional hot reload:
      #   1. evaluate the new files into a fresh, unregistered PackContext;
      #   2. validate everything it declares against the live registries
      #      (ignoring the pack's own current registrations);
      #   3. swap: unregister the old version, register the new one;
      #   4. if any registration still fails, unregister the partial new
      #      version and re-register the previous version, which was valid.
      # Raises ContentError on failure; the previous version stays active.
      # dir: load the pack's files from another directory (a deployment
      # reloading from a release's content, or putting a previous version
      # back); pinning is still enforced.
      def reload(name, dir: nil)
        old = @loaded[name] or raise ContentError, "content pack #{name} is not loaded"
        ctx = build(name, dir: dir)
        validate!(ctx)
        unload(name)
        begin
          apply(ctx)
        rescue StandardError, ScriptError => e
          unload(name)
          begin
            apply(old)
            @loaded[name] = old
          rescue StandardError, ScriptError => restore_error
            Log.exception(restore_error, "restoring previous version of #{name}; the pack is now unloaded")
          end
          @engine.behavior_runner.reattach_all
          raise ContentError, "reload of #{name} failed while registering (#{e.class}: #{e.message}); previous version restored"
        end
        @loaded[name] = ctx
        @replaced&.delete(name)
        @engine.behavior_runner.reattach_all
        missing = @engine.world.npcs.flat_map(&:behaviors).uniq.reject { |b| @engine.content.get(:behavior, b) }
        Log.warn("after reloading #{name}, NPCs reference missing behaviours: #{missing.join(', ')}") unless missing.empty?
        ctx
      end

      # Kinds of definition that can be replaced by themselves (everything
      # that reads them reads the registry each time).
      RELOADABLE = { "conditions" => %i[condition condition_kind], "triggers" => %i[trigger], "timers" => %i[timer] }.freeze

      # Replaces only those definitions of a running pack with what its files
      # say now: the whole pack is read and checked as for a full reload
      # (pinning included), but commands, hooks, tasks and every other
      # definition stay as they run. What was there before is kept for
      # #undo_definitions. If the new ones cannot be taken up, the old ones
      # are back before this returns.
      def reload_definitions(name, parts)
        old = @loaded[name] or raise ContentError, "content pack #{name} is not loaded"
        kinds = parts.flat_map { |x| RELOADABLE.fetch(x.to_s) { raise ContentError, "#{x} cannot be reloaded by themselves (#{RELOADABLE.keys.join(', ')})" } }
        ctx = build(name)
        validate!(ctx)
        before = old.definitions.select { |d| kinds.include?(d.kind) }
        fresh = ctx.definitions.select { |d| kinds.include?(d.kind) }
        swap_definitions(old, kinds, before, fresh)
        (@replaced ||= {})[name] = { kinds: kinds, definitions: before }
        changes(before, fresh)
      end

      # The definitions from before the last #reload_definitions again.
      def undo_definitions(name)
        old = @loaded[name] or raise ContentError, "content pack #{name} is not loaded"
        was = @replaced&.delete(name) or raise ContentError, "nothing of #{name} has been reloaded by itself since it was loaded"
        now = old.definitions.select { |d| was[:kinds].include?(d.kind) }
        swap_definitions(old, was[:kinds], now, was[:definitions])
        changes(now, was[:definitions])
      end

      def swap_definitions(ctx, kinds, from, to)
        put = lambda do |list|
          @engine.content.replace_definitions(ctx.pack_name, kinds, list.each { |d| d.finalize! unless d.frozen? })
          ctx.definitions.reject! { |d| kinds.include?(d.kind) }
          ctx.definitions.concat(list)
          @engine.rebuild_triggers
        end
        put.call(to)
      rescue StandardError, ScriptError => e
        put.call(from)
        raise ContentError, "#{ctx.pack_name}: #{e.message}; the definitions from before are back"
      end

      # What a reload of a pack would change, without changing anything:
      # definitions, commands and hooks that come, go or differ.
      def preview(name)
        old = @loaded[name] or raise ContentError, "content pack #{name} is not loaded"
        ctx = build(name)
        validate!(ctx)
        names = ->(c) { c.commands.map { |n, _, _| n.to_s } }
        { "definitions" => changes(old.definitions, ctx.definitions), "commands" => { "new" => names.(ctx) - names.(old), "gone" => names.(old) - names.(ctx) },
          "hooks" => [old.hooks.size, ctx.hooks.size], "tasks" => [old.timers.size, ctx.timers.size] }
      end

      # {"new" => [...], "gone" => [...], "changed" => [...]} by kind and id.
      def changes(from, to)
        a = from.to_h { |d| [d.to_s, d] }
        b = to.to_h { |d| [d.to_s, d] }
        says = ->(d) { [d.attributes.inspect.gsub(/0x\h+/, ""), d.hooks.transform_values { |h| h.respond_to?(:source_location) ? h.source_location&.last : nil }] }
        { "new" => b.keys - a.keys, "gone" => a.keys - b.keys, "changed" => (a.keys & b.keys).reject { |k| says.(a[k]) == says.(b[k]) } }
      end

      # Evaluates and validates a pack without registering anything
      # (copyover preflight).
      def check(name)
        validate!(build(name))
        true
      end

      # Evaluates and validates a pack's new files from another directory
      # (a deployment's staged release), registering nothing. Pinning is
      # checked by the deployment itself (its new digests need approval).
      def check_dir(name, dir)
        raise ContentError, "invalid content pack name #{name.inspect}" unless NAME_PATTERN.match?(name.to_s)

        ctx = PackContext.new(name, File.realpath(dir), earlier_packs(name))
        file = File.join(ctx.root, "pack.rb")
        ctx.instance_eval(File.read(file, encoding: "UTF-8"), file, 1)
        validate!(ctx)
        true
      end

      # Dry-run of everything `apply` would register. Raises ContentError
      # listing every problem found.
      def validate!(ctx)
        name = ctx.pack_name
        owner = owner_for(name)
        problems = []
        registry = @engine.content
        kinds = registry.kinds + ctx.kinds
        ctx.kinds.each do |k|
          problems << "kind :#{k} is invalid" unless k.to_s.match?(/\A[a-z][a-z0-9_]{0,31}\z/)
        end
        seen = {}
        ctx.definitions.each do |d|
          problems << "#{d}: unknown kind :#{d.kind}" unless kinds.include?(d.kind)
          problems << "#{d}: defined twice in this pack" if seen[[d.kind, d.id]]
          seen[[d.kind, d.id]] = true
          other = registry.get(d.kind, d.id)
          problems << "#{d}: already defined by #{other.pack}" if other && other.pack != name
          Array(d[:timers]).each do |t|
            problems << "#{d}: timer interval must be >= 0.1s" unless t[:interval].to_f >= 0.1
          end
        end
        problems.concat(definition_problems(ctx))
        ctx.commands.each do |cname, opts, block|
          cname = cname.to_s.downcase
          problems << "command '#{cname}': invalid name" unless Commands::Registry::NAME_PATTERN.match?(cname)
          problems << "command '#{cname}': no handler" unless block
          existing = @engine.commands.find(cname)
          if existing && existing.owner != owner && !opts[:override] && !Commands::Registry::YIELDING.include?(existing.owner)
            problems << "command '#{cname}' already registered by #{existing.owner} (use override: true)"
          end
          unknown = opts.keys - %i[aliases capability category usage help priority abbrev hidden override]
          problems << "command '#{cname}': unknown options #{unknown.join(', ')}" unless unknown.empty?
          if opts[:capability] && !Permissions::CAPABILITIES.values.flatten.include?(opts[:capability].to_s)
            problems << "command '#{cname}': unknown capability #{opts[:capability]}"
          end
        end
        ctx.channels.each do |cname, _opts|
          ch = @engine.channels[cname]
          problems << "channel '#{cname}' already registered by #{ch.owner}" if ch && ch.owner != owner
        end
        ctx.msdp_variables.each do |vname, _|
          var = @engine.instance_variable_get(:@msdp_variables)[vname.to_s.upcase]
          problems << "MSDP variable #{vname} already defined by #{var.owner}" if var && var.owner != owner
        end
        ctx.hooks.each do |event, priority, _|
          problems << "hook :#{event}: priority must be an Integer" unless priority.is_a?(Integer)
        end
        ctx.timers.each { |interval, _, _| problems << "timer interval must be >= 0.1s" unless interval.to_f >= 0.1 }
        @engine.rpg.check_pack(name, ctx.rpg_ops, ctx.rpg_hooks).each { |p| problems << "statistics: #{p}" }
        @engine.gear.check_pack(name, ctx.gear_ops, ctx.gear_hooks).each { |p| problems << "equipment: #{p}" }
        @engine.combat.check_pack(name, ctx.combat_ops, ctx.combat_hooks).each { |p| problems << "combat: #{p}" }
        @engine.vehicles.check_pack(name, ctx.vehicle_ops, ctx.vehicle_hooks).each { |p| problems << "vehicles: #{p}" }
        @engine.economy.check_pack(name, ctx.economy_ops, ctx.economy_hooks).each { |p| problems << "economy: #{p}" }
        @engine.appearance.check_pack(name, ctx.appearance_ops, ctx.appearance_hooks).each { |p| problems << "appearance: #{p}" }
        @engine.companions.check_pack(name, ctx.companion_ops, ctx.companion_hooks).each { |p| problems << "companions: #{p}" }
        @engine.parties.check_pack(name, ctx.party_ops, ctx.party_hooks).each { |p| problems << "parties: #{p}" }
        @engine.notes.check_pack(name, ctx.notes_ops, ctx.notes_hooks).each { |p| problems << "notes: #{p}" }
        @engine.extraction.check_pack(name, ctx.extraction_ops, ctx.extraction_hooks).each { |p| problems << "extraction: #{p}" }
        @engine.territories.check_pack(name, ctx.territory_ops, ctx.territory_hooks).each { |p| problems << "territory: #{p}" }
        @engine.properties.check_pack(name, ctx.property_ops, ctx.property_hooks).each { |p| problems << "property: #{p}" }
        @engine.warfare.check_pack(name, ctx.warfare_ops, ctx.warfare_hooks).each { |p| problems << "warfare: #{p}" }
        @engine.construction.check_pack(name, ctx.construction_ops, ctx.construction_hooks).each { |p| problems << "construction: #{p}" }
        @engine.achievements.check_pack(name, ctx.achievement_ops, ctx.achievement_hooks).each { |p| problems << "achievements: #{p}" }
        return true if problems.empty?

        raise ContentError, "content pack #{name} failed validation:\n  #{problems.join("\n  ")}"
      end

      # Conditions, triggers and timers a pack defines (the kinds of
      # condition it brings itself are known to them).
      def definition_problems(ctx)
        known = ctx.definitions.select { |d| d.kind == :condition_kind }.map { |d| d.id.to_s }
        ctx.definitions.filter_map do |d|
          case d.kind
          when :condition then Conditions.check!(Conditions.data_of(d)["when"].to_s, known: known)
          when :condition_kind then raise ValidationError, "needs a met block: met { |c, value| ... }" unless d.hook?(:met)
          when :trigger then Triggers.check(Conditions.data_of(d), known: known)
          when :timer then Timers.check(Conditions.data_of(d), known: known)
          end
          nil
        rescue ValidationError => e
          "#{d.kind} #{d.id}: #{e.message}"
        end
      end

      def unload(name)
        owner = owner_for(name)
        @engine.unregister_msdp_owner(owner)
        @engine.unregister_gmcp_owner(owner)
        @engine.localization.pack_unloaded(name)
        @engine.content.remove_pack(name)
        @engine.commands.unregister_owner(owner)
        @engine.events.unsubscribe_owner(owner)
        @engine.channels.unregister_owner(owner)
        @engine.scheduler.cancel_owner(owner)
        @engine.rpg.pack_unloaded(name)
        @engine.gear.pack_unloaded(name)
        @engine.combat.pack_unloaded(name)
        @engine.vehicles.pack_unloaded(name)
        @engine.economy.pack_unloaded(name)
        @engine.appearance.pack_unloaded(name)
        @engine.companions.pack_unloaded(name)
        @engine.parties.pack_unloaded(name)
        @engine.notes.pack_unloaded(name)
        @engine.extraction.pack_unloaded(name)
        @engine.territories.pack_unloaded(name)
        @engine.properties.pack_unloaded(name)
        @engine.warfare.pack_unloaded(name)
        @engine.construction.pack_unloaded(name)
        @engine.achievements.pack_unloaded(name)
        @loaded.delete(name)
        @engine.content_changed if @engine.respond_to?(:content_changed)
      end

      def owner_for(name) = "pack:#{name}"

      # Copies seed area files from packs into the data directory once.
      # A pack's world expansions (World::SeedExpansion): in a world
      # that has none of the pack's areas yet, everything is seeded and its
      # expansions count as applied; in a world seeded by an older release,
      # areas an unapplied expansion adds are left for the administrator's
      # 'bin/yamimud --expand-seeds', and the boot says so.
      def seed_worlds!
        store = @engine.store
        seeded = store.read_json(SEEDED_FILE) || {}
        applied = store.read_json(World::SeedExpansion::APPLIED_FILE) || {}
        changed = false
        expansions_changed = false
        @newly_seeded = {}
        @loaded.each_key do |name|
          changed = true if seed_zones(name, store, seeded)
          dir = File.join(pack_dir(name), "world")
          next unless File.directory?(dir)

          docs = Dir.glob(File.join(dir, "*.json")).sort.filter_map do |file|
            JSON.parse(File.read(file, encoding: "UTF-8"), max_nesting: 64)
          rescue JSON::ParserError => e
            Log.error("content pack #{name}: invalid seed file #{File.basename(file)}: #{e.message}")
            nil
          end
          docs.each { |d| (@area_packs ||= {})[d["key"].to_s] = name } # (1.0.11: which pack an area comes from)
          manifests = begin
            World::SeedExpansion.manifests(pack_dir(name))
          rescue ContentError, JSON::ParserError => e
            Log.error("content pack #{name}: #{e.message}")
            []
          end
          fresh = docs.none? { |d| seeded.key?(d["key"].to_s) }
          pending = manifests.reject { |m| World::SeedExpansion.applied?(applied["#{name}:#{m['name']}"]) }
          deferred = fresh ? [] : pending.flat_map { |m| Array(m["new_areas"]) }
          docs.each do |doc|
            key = doc["key"].to_s
            next if seeded.key?(key) || !ID.key?(key)
            next if deferred.include?(key)

            target = "#{World::AREA_DIR}/#{key}.json"
            doc = doc.except("parent") if doc["parent"] && !zone_stored?(store, doc["parent"])
            store.write_json(target, doc) unless store.exist?(target)
            seeded[key] = { "pack" => name, "at" => Time.now.utc.iso8601 }
            @newly_seeded[key] = name
            changed = true
            Log.info("seeded area #{key} from content pack #{name}")
          end
          if fresh
            pending.each { |m| applied["#{name}:#{m['name']}"] = { "state" => "applied", "at" => Time.now.utc.iso8601, "seeded" => true } }
            expansions_changed ||= !pending.empty?
          elsif !pending.empty?
            partial = pending.select { |m| applied["#{name}:#{m['name']}"].is_a?(Hash) }
            unless partial.empty?
              Log.warn("content pack #{name}: the world expansion #{partial.map { |m| m['name'] }.join(', ')} is partially applied " \
                       "(some additions were skipped); 'bin/yamimud --expand-seeds #{name}' shows what is left")
            end
            pending -= partial
          end
          if !fresh && !pending.empty?
            Log.error("content pack #{name}: this world was seeded by an earlier release and the world expansion " \
                      "#{pending.map { |m| m['name'] }.join(', ')} is not applied yet. Stop the server and run " \
                      "'bin/yamimud --config <config> --expand-seeds #{name}' to preview it, then add --apply.")
          end
        end
        store.write_json(SEEDED_FILE, seeded) if changed
        store.write_json(World::SeedExpansion::APPLIED_FILE, applied) if expansions_changed
      end

      private

      # (1.1.4) Zones a pack brings for its areas: content/<pack>/geography.json,
      # {"zones": [{"key", "level", "name", "parent", ...}]}. Put into the
      # world's geography once, like areas: what builders change or remove
      # afterwards stays so. A zone of a level the game does not have, or
      # inside one it does not have, is left out.
      def seed_zones(name, store, seeded)
        file = File.join(pack_dir(name), "geography.json")
        return false unless File.file?(file)

        list = Array(JSON.parse(File.read(file, encoding: "UTF-8"), max_nesting: 64)["zones"])
        fresh = list.select { |z| ID.key?(z["key"].to_s) && !seeded.key?("zone:#{z['key']}") }
        return false if fresh.empty?

        geo = store.read_json(Geography::FILE) || { "format" => Geography::FORMAT, "zones" => [] }
        have = Array(geo["zones"])
        levels = @engine.world.hierarchy || Geography::DEFAULT_LEVELS
        fresh.each do |z|
          seeded["zone:#{z['key']}"] = { "pack" => name, "at" => Time.now.utc.iso8601 }
          next if have.any? { |x| x["key"] == z["key"] }
          next Log.warn("content pack #{name}: zone #{z['key']} left out: world.hierarchy has no level #{z['level']}") unless levels.include?(z["level"])
          next Log.warn("content pack #{name}: zone #{z['key']} left out: there is no zone #{z['parent']}") if z["parent"] && have.none? { |x| x["key"] == z["parent"] }

          have << Zone.from_h(z).to_h
          Log.info("seeded zone #{z['key']} from content pack #{name}")
        end
        store.write_json(Geography::FILE, geo.merge("zones" => have))
        true
      rescue JSON::ParserError, ValidationError => e
        Log.error("content pack #{name}: geography.json: #{e.message}")
        false
      end

      def zone_stored?(store, key) = Array((store.read_json(Geography::FILE) || {})["zones"]).any? { |z| z["key"] == key }

      # The loaded packs that come before this one (PackContext#pack?): by the
      # configured order, which a reload doesn't change.
      def earlier_packs(name)
        order = Array(@engine.config["game.content_packs"]).map(&:to_s)
        before = order.include?(name.to_s) ? order.take_while { |n| n != name.to_s } : @loaded.keys.map(&:to_s)
        before & @loaded.keys.map(&:to_s)
      end

      def build(name, dir: nil)
        dir = dir ? File.realpath(dir) : pack_dir(name)
        Pinning.verify!(@engine.config, name, dir)
        ctx = PackContext.new(name, dir, earlier_packs(name))
        file = File.join(dir, "pack.rb")
        ctx.instance_eval(File.read(file, encoding: "UTF-8"), file, 1) # (packs may name things in any script: "₵")
        ctx
      end

      def apply(ctx)
        name = ctx.pack_name
        owner = owner_for(name)
        Faults.check!(:loader_apply, pack: name)
        @engine.localization.pack_loaded(name, ctx.root)
        ctx.kinds.each { |k| @engine.content.define_kind(k, owner: name) }
        ctx.definitions.each do |d|
          d.finalize!
          @engine.content.add(d)
        end
        ctx.channels.each { |cname, opts| @engine.channels.register(cname, owner: owner, **opts) }
        ctx.commands.each { |cname, opts, block| @engine.commands.register(cname, owner: owner, **opts, &block) }
        ctx.hooks.each { |event, priority, block| @engine.events.subscribe(event, priority: priority, owner: owner, transactional: true, &block) }
        ctx.msdp_variables.each { |vname, block| @engine.register_msdp_variable(vname, owner: owner, &block) }
        ctx.gmcp_packages.each { |gname, opts, block| @engine.register_gmcp_package(gname, owner: owner, **opts, &block) }
        ctx.timers.each do |interval, tname, block|
          @engine.scheduler.every(interval, owner: owner, name: tname || "#{name} timer") { block.call(@engine.api) }
        end
        @engine.rpg.pack_loaded(name, ctx.rpg_ops, ctx.rpg_hooks)
        @engine.gear.pack_loaded(name, ctx.gear_ops, ctx.gear_hooks)
        @engine.combat.pack_loaded(name, ctx.combat_ops, ctx.combat_hooks)
        @engine.vehicles.pack_loaded(name, ctx.vehicle_ops, ctx.vehicle_hooks)
        @engine.economy.pack_loaded(name, ctx.economy_ops, ctx.economy_hooks)
        @engine.appearance.pack_loaded(name, ctx.appearance_ops, ctx.appearance_hooks)
        @engine.companions.pack_loaded(name, ctx.companion_ops, ctx.companion_hooks)
        @engine.parties.pack_loaded(name, ctx.party_ops, ctx.party_hooks)
        @engine.notes.pack_loaded(name, ctx.notes_ops, ctx.notes_hooks)
        @engine.extraction.pack_loaded(name, ctx.extraction_ops, ctx.extraction_hooks)
        @engine.territories.pack_loaded(name, ctx.territory_ops, ctx.territory_hooks)
        @engine.properties.pack_loaded(name, ctx.property_ops, ctx.property_hooks)
        @engine.warfare.pack_loaded(name, ctx.warfare_ops, ctx.warfare_hooks)
        @engine.construction.pack_loaded(name, ctx.construction_ops, ctx.construction_hooks)
        @engine.achievements.pack_loaded(name, ctx.achievement_ops, ctx.achievement_hooks)
        @engine.content_changed if @engine.respond_to?(:content_changed)
      end
    end
  end
end
