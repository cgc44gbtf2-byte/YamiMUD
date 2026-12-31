# frozen_string_literal: true

module YamiMUD
  module Gear
    # The merged, validated definitions in force: content packs' declarations
    # (define / configure / remove, in game.content_packs order), then the
    # builders' global records on top (enabled: false removes). Immutable;
    # every build has a new version, which caches compare against. Invalid
    # definitions are left out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      attr_reader :version, :problems, :overridden, :hooks, :policy, :proto_sets, :tag_sets

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # (1.0.11) kind => {id => the pack that defined it}
        ops.each do |pack, (kind, verb, id, attrs)|
          (@origins[kind] ||= {})[id.to_s] = pack if verb == :define
          next unless KINDS.key?(kind)

          if kind == :policy
            policy.merge!(attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            policy.merge!((recs["default"] || {}).except("enabled", "notes"))
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @defs = {}
        # Order matters: kinds referred to are built first.
        %i[slot layout category damage quality rarity condition encumbrance material weapon_class station discipline
           component attachment affix recipe adv_schema adv_resource enhancement adv_service rank specialization set resonance loot].each do |kind|
          @defs[kind] = build_all(raw[kind], kind)
        end
        Advancement.cross_check(@defs).each { |p| @problems << p }
        Ascension.cross_check(@defs).each { |p| @problems << p }
        @policy = build_policy(policy)
        @hooks = hooks.freeze
        @proto_sets = index_sets
        @tag_sets = @defs[:set].values.select { |s| s["pieces"].any? { |pc| !pc["tags"].empty? } }.map(&:id).freeze
        @version = self.class.next_version
        @empty = @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def ids(kind) = @defs.fetch(kind).keys
      def policy_value(key) = @policy[key.to_s]

      KINDS.each_key do |kind|
        next if kind == :policy

        define_method(kind) { |id| @defs[kind][id.to_s] if id }
      end

      # Resolves a word (id, name, prefix) within a kind.
      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      # Quality and rarity levels ordered by rank.
      def ranked(kind) = @defs.fetch(kind).values.sort_by { |d| [d["rank"] || 0, d.id] }

      def category_chain(id)
        out = []
        while (c = category(id)) && !out.include?(c.id)
          out << c.id
          id = c["parent"]
        end
        out
      end

      # The slots of a layout: {slot id => count}, inherited and minus disabled.
      def layout_slots(id)
        l = layout(id) or return {}
        l["resolved"] || {}
      end

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden }
          .merge(KINDS.keys.reject { |k| k == :policy }.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      private

      def apply_op(table, kind, verb, id, attrs, pack)
        name = "#{KINDS[kind][:record]} #{id}"
        case verb
        when :define
          if table.key?(id)
            @problems << "#{name}: already defined by #{table[id]['origin']} (configure it instead)"
          else
            table[id] = attrs.merge("origin" => pack)
          end
        when :configure
          if table.key?(id)
            table[id] = table[id].merge(attrs).merge("origin" => "#{table[id]['origin']}+#{pack}")
          else
            @problems << "#{name}: configured by #{pack} but not defined (packs load in game.content_packs order)"
          end
        when :remove
          @problems << "#{name}: removed by #{pack} but not defined" unless table.delete(id)
        end
      end

      def apply_record(table, kind, id, data)
        return unless data.is_a?(Hash)

        key = "#{KINDS[kind][:record]}:#{id}"
        if data["enabled"] == false
          @overridden[key] = "removed" if table.delete(id)
          return
        end
        @overridden[key] = table.key?(id) ? "changed" : "added"
        table[id] = (table[id] || {}).merge(data.except("enabled", "notes"))
                                     .merge("origin" => table.key?(id) ? "#{table[id]['origin']}+studio" : "studio")
      end

      def build_all(table, kind)
        out = {}
        @defs[kind] = out # visible to self-references while building (parents, nesting)
        spec = KINDS[kind][:fields]
        table.each do |id, attrs|
          Gear.id!(id, "id")
          data = {}
          attrs.each do |k, v|
            next if k == "origin"

            f = spec[k] or raise ValidationError, "unknown field #{k} (fields: #{spec.keys.join(', ')})"
            val = Gear.field(k, f, v)
            data[k] = val unless val.nil?
          end
          check_refs(kind, data)
          send(:"check_#{kind}", id, data) if respond_to?(:"check_#{kind}", true)
          out[id] = Def.new(kind, id, data, attrs["origin"])
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        sorted = out.sort_by { |id, d| [d["order"] || d["rank"] || 0, id] }.to_h
        sorted.freeze
      end

      def check_refs(kind, data)
        KINDS[kind][:fields].each do |k, f|
          next unless f[:ref] && data[k]

          target = @defs[f[:ref]] || {}
          Array(data[k]).each do |r|
            next if target.key?(r) || (f[:ref] == kind) # self-kind references are checked by the kind

            raise ValidationError, "#{k}: unknown #{KINDS[f[:ref]][:record]} #{r}"
          end
        end
      end

      def build_policy(attrs)
        out = DEFAULT_POLICY.dup
        spec = KINDS[:policy][:fields]
        attrs.each do |k, v|
          f = spec[k.to_s]
          unless f
            @problems << "gear_policy: unknown field #{k}"
            next
          end
          out[k.to_s] = Gear.field(k.to_s, f, v)
        rescue ValidationError => e
          @problems << "gear_policy: #{e.message}"
        end
        %w[craft_score outcomes interrupt material_effects].each { |k| out[k] = DEFAULT_POLICY[k].merge(out[k] || {}) }
        Gear.deep_freeze(out)
      end

      # -- per-kind checks ----------------------------------------------------------

      def slot_lists!(v, what)
        list = Array(v).map { |alt| Array(alt).map { |s| Gear.id!(s, "#{what} slot") } }
        list.each do |alt|
          raise ValidationError, "#{what}: an empty slot alternative" if alt.empty?

          alt.each { |s| raise ValidationError, "#{what}: unknown equip_slot #{s}" unless @defs[:slot].key?(s) }
        end
        list
      end

      def check_category(id, data)
        data["slots"] = slot_lists!(data["slots"], "slots") if data["slots"]
        seen = [id]
        p = data["parent"]
        while p
          raise ValidationError, "parent: a cycle through #{p}" if seen.include?(p)

          seen << p
          p = @defs[:category][p]&.[]("parent")
        end
      end

      def check_layout(id, data)
        slots = {}
        if (parent = data["inherits"])
          pl = @defs[:layout][parent] or raise ValidationError, "inherits: unknown body_layout #{parent} (define it first)"
          slots.merge!(pl["resolved"])
        end
        (data["slots"] || {}).each do |s, n|
          raise ValidationError, "slots: unknown equip_slot #{s}" unless @defs[:slot].key?(s)

          c = Integer(n, exception: false)
          raise ValidationError, "slots.#{s}: a count 0-16" unless c&.between?(0, 16)

          c.zero? ? slots.delete(s) : slots[s] = c
        end
        Array(data["disabled"]).each { |s| slots.delete(s) }
        raise ValidationError, "has no slots" if slots.empty?

        data["resolved"] = slots
        _ = id
      end

      def check_material(_id, data)
        (data["damage"] || {}).each do |dt, props|
          raise ValidationError, "damage: unknown damage_type #{dt}" unless @defs[:damage].key?(dt)
          raise ValidationError, "damage.#{dt} must be an object like {\"resist\": 0.2}" unless props.is_a?(Hash)

          props.each do |k, v|
            raise ValidationError, "damage.#{dt}: #{k} is not resist, vulnerable, immune or penetration" unless %w[resist vulnerable immune penetration].include?(k)

            k == "immune" ? Gear.field("immune", { type: :bool }, v) : Gear.number(v, "damage.#{dt}.#{k}")
          end
        end
      end

      def check_encumbrance(_id, data)
        Gear.check_mods!(data["mods"], "mods") if data["mods"]
        raise ValidationError, "needs above: (percent of carrying capacity)" unless data["above"]
      end

      def check_condition(_id, data)
        raise ValidationError, "needs below: (percent of maximum durability)" unless data["below"]
      end

      def check_weapon_class(_id, data)
        (data["profiles"] || {}).each { |n, p| Gear.check_profile!(p, "profiles.#{n}", @defs[:damage]) }
      end

      def check_affix(_id, data)
        Gear.check_mods!(data["mods"] || [], "mods")
      end

      def check_station(_id, data)
        (data["disciplines"] || []).each { |d| Gear.id!(d, "discipline") }
      end

      def check_recipe(id, data)
        raise ValidationError, "needs outputs" if Array(data["outputs"]).empty? && !data["repair"]

        Gear.check_inputs!(data["inputs"] || [], "inputs")
        Array(data["outputs"]).each_with_index { |o, i| Gear.check_output!(o, "outputs[#{i}]") }
        Array(data["byproducts"]).each_with_index { |o, i| Gear.check_output!(o, "byproducts[#{i}]") }
        (data["outcomes"] || {}).each do |o, spec|
          raise ValidationError, "outcomes: #{o} is not one of #{OUTCOMES.join(', ')}" unless OUTCOMES.include?(o)
          raise ValidationError, "outcomes.#{o} must be an object" unless spec.is_a?(Hash)

          spec.each do |k, v|
            case k
            when "quality", "qty", "consume", "durability" then Gear.number(v, "outcomes.#{o}.#{k}")
            when "byproducts", "outputs" then Array(v).each { |x| Gear.check_output!(x, "outcomes.#{o}.#{k}") }
            when "message" then nil
            else raise ValidationError, "outcomes.#{o}: unknown field #{k}"
            end
          end
        end
        (data["costs"] || {}).each { |r, n| Gear.id!(r, "costs resource") && Gear.number(n, "costs.#{r}").negative? && raise(ValidationError, "costs cannot be negative") }
        (data["money"] || {}).each { |c, n| Gear.id!(c, "currency") && (Integer(n, exception: false) || -1).negative? && raise(ValidationError, "money.#{c} must be a whole number >= 0") }
        (data["substitutions"] || {}).each do |k, alts|
          raise ValidationError, "substitutions.#{k} must list alternatives" unless alts.is_a?(Array)

          alts.each { |a| Gear.check_inputs!([a], "substitutions.#{k}") }
        end
        raise ValidationError, "an assembled recipe needs inputs with part:" if data["assemble"] && Array(data["inputs"]).none? { |i| i["part"] }

        _ = id
      end

      def check_enhancement(_id, data)
        Gear.check_inputs!(data["materials"] || [], "materials")
        Array(data["levels"]).each_with_index do |l, i|
          raise ValidationError, "levels[#{i}] must be an object" unless l.is_a?(Hash)

          Gear.check_mods!(l["mods"] || [], "levels[#{i}].mods")
        end
        Advancement.check_track!(data, @defs)
        Ascension.check_track!(data, @defs)
      end

      def check_specialization(_id, data) = Ascension.check_specialization!(data, @defs)

      def check_adv_schema(_id, data)
        raise ValidationError, "needs tiers" if Array(data["tiers"]).empty?

        Advancement.check_tiers!(data["tiers"], "tiers", @defs)
      end

      def check_adv_resource(id, data) = Advancement.check_resource!(id, data)
      def check_adv_service(_id, data) = Advancement.check_service!(data)
      def check_resonance(_id, data) = Advancement.check_resonance!(data, @defs)
      def check_rank(_id, data) = Ranks.check!(data, @defs)

      def check_set(id, data)
        pieces = Array(data["pieces"])
        raise ValidationError, "needs pieces" if pieces.empty?

        data["pieces"] = pieces.each_with_index.map do |p, i|
          p = { "proto" => p } if p.is_a?(String)
          raise ValidationError, "pieces[#{i}] must be a prototype id or an object" unless p.is_a?(Hash)

          protos = Array(p["protos"] || p["proto"]).map { |r| Gear.field("pieces[#{i}]", { type: :ref }, r) }
          tags = Array(p["tags"] || p["tag"]).map { |t| Gear.id!(t, "pieces[#{i}] tag") }
          raise ValidationError, "pieces[#{i}] needs proto(s) or tag(s)" if protos.empty? && tags.empty?

          slot = p["slot"] && Gear.id!(p["slot"], "pieces[#{i}] slot")
          raise ValidationError, "pieces[#{i}]: unknown equip_slot #{slot}" if slot && !@defs[:slot].key?(slot)

          { "key" => (p["key"] || p["name"]&.downcase&.gsub(/[^a-z0-9]+/, '_') || "piece#{i + 1}").to_s,
            "name" => p["name"]&.to_s, "protos" => protos, "tags" => tags, "slot" => slot }.compact
        end
        n = data["pieces"].size
        min = data["min"] || 1
        max = data["max"] || n
        raise ValidationError, "min (#{min}) must be at most max (#{max})" if min > max

        bonuses = data["bonuses"] || {}
        raise ValidationError, "needs bonuses" if bonuses.empty?

        data["bonuses"] = bonuses.to_h do |count, b|
          c = Integer(count.to_s, exception: false)
          raise ValidationError, "bonuses: #{count} is not a piece count" unless c&.positive?
          raise ValidationError, "bonuses.#{count} must be an object" unless b.is_a?(Hash)

          b.each_key { |k| raise ValidationError, "bonuses.#{count}: unknown field #{k}" unless %w[mods effects unlocks requires name description skills].include?(k) }
          Gear.check_mods!(b["mods"] || [], "bonuses.#{count}.mods")
          Array(b["unlocks"]).each { |u| Gear.id!(u, "unlock") }
          [c.to_s, b]
        end.sort_by { |k, _| k.to_i }.to_h
        Ascension.check_set!(data["ascension"], @defs) if data["ascension"]
        _ = id
      end

      def check_loot(id, data)
        entries = Array(data["entries"]) + Array(data["guaranteed"])
        raise ValidationError, "needs entries" if entries.empty?

        entries.each_with_index do |e, i|
          raise ValidationError, "entries[#{i}] must be an object" unless e.is_a?(Hash)

          kinds = %w[item table set nothing].select { |k| e.key?(k) }
          raise ValidationError, "entries[#{i}] needs one of item, table, set or nothing" unless kinds.size == 1

          Gear.field("item", { type: :ref }, e["item"]) if e["item"]
          if e["table"]
            raise ValidationError, "entries[#{i}]: a table cannot contain itself" if e["table"] == id
            raise ValidationError, "entries[#{i}]: unknown loot_table #{e['table']} (define nested tables first)" unless @defs[:loot].key?(e["table"])
          end
          raise ValidationError, "entries[#{i}]: unknown item_set #{e['set']}" if e["set"] && !@defs[:set].key?(e["set"])
          Gear.number(e["weight"], "entries[#{i}].weight").negative? && raise(ValidationError, "weights cannot be negative") if e["weight"]
          Gear.range!(e["qty"], "entries[#{i}].qty") if e["qty"]
          Array(e["materials"]).each { |m| @defs[:material].key?(m) || raise(ValidationError, "entries[#{i}]: unknown material #{m}") }
        end
        Gear.range!(data["rolls"], "rolls") if data["rolls"]
        (data["rarity"] || {}).each { |r, w| @defs[:rarity].key?(r) || raise(ValidationError, "rarity: unknown rarity_level #{r}"); Gear.number(w, "rarity.#{r}") }
      end

      # prototype id => [set ids] (for set counting)
      def index_sets
        out = Hash.new { |h, k| h[k] = [] }
        @defs[:set].each_value { |s| s["pieces"].each { |p| p["protos"].each { |r| out[r] << s.id unless out[r].include?(s.id) } } }
        out.default_proc = nil
        out.transform_values(&:freeze).freeze
      end
    end

    module_function

    def range!(v, what)
      case v
      when Array
        raise ValidationError, "#{what}: [min, max]" unless v.size == 2

        a = number(v[0], what)
        b = number(v[1], what)
        raise ValidationError, "#{what}: min above max" if a > b
        raise ValidationError, "#{what}: cannot be negative" if a.negative?

        [a, b]
      else
        n = number(v, what)
        raise ValidationError, "#{what}: cannot be negative" if n.negative?

        [n, n]
      end
    end

    MOD_KEYS = %w[stat resource target op value stacking priority when duration id label].freeze

    # Statistic and resource modifier specs as items, sets and encumbrance
    # give them ({"stat": "strength", "op": "add", "value": 5}). Which
    # statistics and resources exist is checked when applied (the RPG
    # library's definitions can change independently).
    def check_mods!(mods, what)
      raise ValidationError, "#{what} must be a list" unless mods.is_a?(Array)
      raise ValidationError, "#{what}: at most 32 modifiers" if mods.size > 32

      mods.each_with_index do |m, i|
        raise ValidationError, "#{what}[#{i}] must be an object" unless m.is_a?(Hash)

        bad = m.keys - MOD_KEYS
        raise ValidationError, "#{what}[#{i}]: unknown fields #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "#{what}[#{i}] needs stat: or resource:" unless m["stat"] || m["resource"]

        id!(m["stat"] || m["resource"], "#{what}[#{i}] stat")
        op = (m["op"] || "add").to_s
        raise ValidationError, "#{what}[#{i}]: op must be one of #{RPG::OPS.join(', ')}" unless RPG::OPS.include?(op)

        target = (m["target"] || (m["resource"] ? "max" : "stat")).to_s
        raise ValidationError, "#{what}[#{i}]: target must be one of #{RPG::MODIFIER_TARGETS.join(', ')}" unless RPG::MODIFIER_TARGETS.include?(target)

        number(m["value"], "#{what}[#{i}].value")
      end
      mods
    end

    INPUT_KEYS = %w[item tag material category qty part consume min_quality key name].freeze

    def check_inputs!(list, what)
      raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

      list.each_with_index do |inp, i|
        raise ValidationError, "#{what}[#{i}] must be an object" unless inp.is_a?(Hash)

        bad = inp.keys - INPUT_KEYS
        raise ValidationError, "#{what}[#{i}]: unknown fields #{bad.join(', ')}" unless bad.empty?

        sel = %w[item tag material category].select { |k| inp[k] }
        raise ValidationError, "#{what}[#{i}] needs item, tag, material or category" if sel.empty?

        field("item", { type: :ref }, inp["item"]) if inp["item"]
        %w[tag material category part min_quality].each { |k| id!(inp[k], "#{what}[#{i}].#{k}") if inp[k] }
        q = inp["qty"] || 1
        raise ValidationError, "#{what}[#{i}].qty must be a whole number from 1" unless q.is_a?(Integer) && q.between?(1, 100_000)
      end
    end

    def check_output!(o, what)
      raise ValidationError, "#{what} must be an object like {\"item\": \"area:key\", \"qty\": 1}" unless o.is_a?(Hash)

      field("item", { type: :ref }, o["item"]) or raise ValidationError, "#{what} needs item:"
      range!(o["qty"], "#{what}.qty") if o["qty"]
      number(o["chance"], "#{what}.chance").between?(0, 1) || raise(ValidationError, "#{what}.chance is 0-1") if o["chance"]
      id!(o["quality"], "#{what}.quality") if o["quality"]
    end

    PROFILE_KEYS = %w[name damage types interval execution recovery reach range hands ammo capacity reload penetration
                      block parry mods effects throwable notes rooms effective falloff damage_falloff projectile action
                      accuracy pattern hits stats crit prep min_band noun rounds].freeze

    # A profile's noun names its blow in combat messages ("Dov's arrow",
    # "the lance of light"): plain words, no colour codes or markup.
    PROFILE_NOUN = /\A[[:alpha:]][[:alpha:] '\-]{0,39}\z/

    # A weapon attack profile ("thrust", "sweep", "throw"): data for the
    # future combat system. Nothing here resolves an attack.
    # What a blow with this weapon profile is called in combat (the same
    # rule combat uses for a wielded weapon): its noun; for a weapon that
    # shoots (not a thrown one), its ammunition, else "shot"; else the
    # profile's name. Shown by the Studio's item preview.
    def profile_noun(name, p)
      p ||= {}
      return p["noun"].to_s if p["noun"]
      if !p["throwable"] && (p["ammo"] || p["rooms"] || p["range"])
        ammo = p["ammo"].is_a?(Hash) ? p["ammo"]["type"] : nil
        return ammo ? ammo.to_s.tr("_", " ") : "shot"
      end
      name.to_s
    end

    def check_profile!(p, what, damage_defs)
      raise ValidationError, "#{what} must be an object" unless p.is_a?(Hash)

      bad = p.keys - PROFILE_KEYS
      raise ValidationError, "#{what}: unknown fields #{bad.join(', ')}" unless bad.empty?

      if p.key?("noun")
        n = p["noun"]
        unless n.is_a?(String) && n.match?(PROFILE_NOUN) && n == n.strip && !n.include?("  ")
          raise ValidationError, "#{what}.noun must be 1 to 40 letters, spaces, apostrophes or hyphens (e.g. \"arrow\", \"lance of light\")"
        end
      end
      range!(p["damage"], "#{what}.damage") if p["damage"]
      range!(p["range"], "#{what}.range") if p["range"]
      %w[interval execution recovery reach capacity reload penetration block parry rooms effective falloff damage_falloff
         accuracy hits crit prep].each do |k|
        next unless p[k]

        n = number(p[k], "#{what}.#{k}")
        raise ValidationError, "#{what}.#{k} cannot be negative" if n.negative?
      end
      if p.key?("stats") # (1.0.39) what its damage grows with, in place of the damage category's: {"perception": 1.5}
        ok = p["stats"].is_a?(Hash) && !p["stats"].empty? && p["stats"].all? { |k, n| k.to_s.match?(/\A[a-z][a-z0-9_.]*\z/) && n.is_a?(Numeric) && n.between?(0, 100) }
        raise ValidationError, "#{what}.stats names statistics and their weight, e.g. {\"perception\": 1.5}" unless ok
      end
      if p["rounds"] # (1.0.35) [preparation, execution, recovery] in a rounds mode
        ok = p["rounds"].is_a?(Array) && p["rounds"].size.between?(1, 3) && p["rounds"].all? { |n| n.is_a?(Integer) && n.between?(0, 10) }
        raise ValidationError, "#{what}.rounds is [preparation, execution, recovery], whole rounds from 0 to 10" unless ok
      end
      types = p["types"]
      types = types.keys if types.is_a?(Hash)
      Array(types).each { |t| damage_defs.key?(t) || raise(ValidationError, "#{what}: unknown damage_type #{t}") } unless damage_defs.empty?
      check_mods!(p["mods"], "#{what}.mods") if p["mods"]
      p
    end
  end
end
