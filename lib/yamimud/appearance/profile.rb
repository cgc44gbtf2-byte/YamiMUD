# frozen_string_literal: true

module YamiMUD
  module Appearance
    # What an entity looks like, before anyone looks (mixed into
    # Appearance::System).
    #
    # Saved data (entity.appearance_data, with the entity; "appearance" in
    # its file):
    #   "v"    format (1)
    #   "t"    template id (else the prototype's, else the policy's default)
    #   "a"    attributes {id => value}; marks attributes hold [{"text", "part"}]
    #   "f"    body features {part => feature id | "none"}
    #   "sd"   a custom short description; "d" a custom long one; "m" mode
    #   "mods" temporary modifications [{"id", "mod", "a", "f", "until"}]
    #   "tf"   transformations [{"id", "tf", "at", "until", "src"}]
    #   "dg"   applied disguises [{"id", "dg", "at", "until", "src", "as"}]
    #   "known" recognition records of others (see Identity)
    #   "dt"   disguises this observer has seen through {persona => at}
    #   "gen"  nothing: generations are runtime only (cache keys)
    #
    # NPC and vehicle prototypes carry defaults ("appearance" in the
    # prototype: template, attributes, features, short, description, mode,
    # known); an instance saves only what differs. Entities from before
    # 0.22.0 have no data and get their template's defaults.
    module Profile
      FORMAT = 1
      Look = Struct.new(:template, :attrs, :concealed, :features, :adjectives, :noun, :pronoun, :voice, :effects,
                        :senses, :recognition, :difficulty, :transforms, :disguises, :short_override, keyword_init: true)

      def data(e) = e.appearance_data
      def proto_look(e)
        return EMPTY unless e.respond_to?(:proto_id) && e.proto_id

        (world&.prototype(e.proto_id)&.data&.[]("appearance")) || EMPTY
      end
      def kind_of(e)
        return "vehicle" if e.is_a?(Vehicle)
        return "character" if e.is_a?(Character)
        return "mount" if e.is_a?(Mobile) && (vs = @engine.vehicles).enabled? && vs.controllable?(e)
        return "npc" if e.is_a?(Actor)

        "item"
      end

      def template_id(e)
        explicit = data_of(e)["t"] || proto_look(e)["template"]
        return explicit if explicit && @defs.template_view(explicit)

        case kind_of(e)
        when "character" then policy("default_template")
        when "npc" then policy("npc_template") || policy("default_template")
        when "mount" then policy("mount_template") || policy("npc_template")
        when "vehicle" then policy("vehicle_template")
        end
      end

      # The saved data, or a shared empty hash (reading never creates data).
      def data_of(e) = e.appearance_data? ? e.appearance_data : EMPTY

      def base_template(e) = @defs.template_view(template_id(e))

      # Attributes with defaults: template, prototype, then the entity's own.
      def base_attrs(e, tmpl = base_template(e))
        out = {}
        (tmpl ? tmpl["attrs"] : {}).each { |aid, spec| out[aid] = spec["default"] unless spec["default"].nil? }
        (proto_look(e)["attributes"] || {}).each { |k, v| out[k] = v }
        data_of(e).fetch("a", EMPTY).each { |k, v| out[k] = v }
        out
      end

      def base_features(e, tmpl = base_template(e))
        out = {}
        out.merge!(tmpl["features"]) if tmpl
        out.merge!(proto_look(e)["features"] || {})
        out.merge!(data_of(e).fetch("f", EMPTY))
        out
      end

      # -- what is in force now --------------------------------------------------------------

      def live_list(e, key)
        list = data_of(e)[key]
        return [] unless list.is_a?(Array) && !list.empty?

        now = wall_now
        live = list.select { |x| x["until"].nil? || x["until"].to_f > now }
        if live.size != list.size
          gone = list - live
          e.appearance_data[key] = live
          e.appearance_data.delete(key) if live.empty?
          touched(e)
          gone.each { |x| expired(e, key, x) }
        end
        live
      end

      def transformations(e)
        live_list(e, "tf").filter_map { |x| (d = @defs.transformation(x["tf"])) && [x, d] }
                          .sort_by { |x, d| [d["priority"] || 0, x["at"].to_f] }
      end

      def temporary_mods(e) = live_list(e, "mods")

      # What the entity looks like, disguises included (they are on it);
      # whether an observer sees through them is Identity's business.
      def look(e)
        tmpl = base_template(e)
        tfs = transformations(e)
        tfs.each { |_, d| (t = @defs.template_view(d["template"])) && (tmpl = t) }
        attrs = base_attrs(e, base_template(e))
        attrs = tmpl["attrs"].keys.to_h { |k| [k, attrs[k].nil? ? tmpl["attrs"][k]["default"] : attrs[k]] }.compact if tmpl && !tmpl.equal?(base_template(e))
        temporary_mods(e).each { |m| attrs.merge!(m["a"] || {}) }
        features = base_features(e, base_template(e))
        temporary_mods(e).each { |m| features.merge!(m["f"] || {}) }
        concealed = []
        adjectives = []
        effects = []
        senses = []
        noun = nil
        voice = nil
        recognition = "normal"
        difficulty = 0.0
        tfs.each do |_, d|
          attrs.merge!(d["overrides"] || {})
          features.merge!(d["features"] || {})
          concealed.concat(Array(d["conceals"]))
          adjectives.concat(Array(d["adjectives"]))
          effects.concat(Array(d["effects"]))
          senses.concat(Array(d["senses"]))
          noun = d["noun"] if d["noun"]
          voice = d["voice"] if d["voice"]
          if d["recognition"] && d["recognition"] != "normal"
            recognition = d["recognition"] if recognition != "unrecognizable"
            difficulty = [difficulty, (d["difficulty"] || 50).to_f].max
          end
        end
        dgs = disguises(e)
        dgs.each do |inst|
          d = inst[:def]
          attrs.merge!(d["overrides"] || {})
          attrs.merge!(inst[:as] || {})
          concealed.concat(Array(d["conceals"]) - %w[identity voice noun])
          adjectives.concat(Array(d["adjectives"]))
          noun = d["noun"] if d["noun"]
          voice = d["voice"] if d["voice"]
        end
        senses.concat(entity_senses(e))
        Look.new(template: tmpl, attrs: attrs, concealed: concealed.uniq, features: features, adjectives: adjectives.uniq,
                 noun: noun, pronoun: pronoun_of(e, tmpl, attrs), voice: voice, effects: effects.uniq, senses: senses.uniq,
                 recognition: recognition, difficulty: difficulty, transforms: tfs, disguises: dgs,
                 short_override: data_of(e)["sd"] || proto_look(e)["short"])
      end

      def entity_senses(e) = e.flags.filter_map { |f| f.delete_prefix("sense_") if f.start_with?("sense_") }

      def pronoun_of(e, tmpl, attrs)
        if tmpl
          if (na = tmpl["noun_attribute"]) && (v = attrs[na]) && (p = (tmpl["pronouns"] || {})[v.to_s])
            return @defs.pronoun_set(p)
          end
          return @defs.pronoun_set(tmpl["pronoun"]) if tmpl["pronoun"]
        end
        @defs.pronoun_set(e.is_a?(Vehicle) || e.is_a?(Item) ? "it" : "they")
      end

      def noun_of(look)
        return look.noun if look.noun

        t = look.template or return nil
        if (na = t["noun_attribute"]) && (v = look.attrs[na]) && (n = (t["nouns"] || {})[v.to_s])
          return n
        end
        t["noun"]
      end

      # -- validation --------------------------------------------------------------------------

      # The value as stored, or ValidationError with a reason players read.
      def coerce(spec, aid, value)
        name = spec["name"] || aid.tr("_", " ")
        case spec["type"]
        when "choice"
          s = value.to_s.strip.downcase
          opt = spec["options"].find { |o| o["value"].downcase == s || o["label"].to_s.downcase == s } ||
                spec["options"].find { |o| o["value"].downcase.start_with?(s) } if !s.empty?
          raise ValidationError, "#{name.capitalize} must be one of: #{spec['options'].map { |o| o['label'] || o['value'] }.join(', ')}." unless opt

          opt["value"]
        when "number"
          f = value.is_a?(Numeric) ? value.to_f : Float(value.to_s[/-?\d+(?:\.\d+)?/] || "x", exception: false)
          raise ValidationError, "#{name.capitalize} must be a number#{spec['unit'] ? " (#{spec['unit']})" : ''}." unless f&.finite?
          raise ValidationError, "#{name.capitalize} must be at least #{fmt_num(spec['min'])}." if spec["min"] && f < spec["min"]
          raise ValidationError, "#{name.capitalize} must be at most #{fmt_num(spec['max'])}." if spec["max"] && f > spec["max"]

          f == f.round ? f.round : f.round(2)
        when "bool"
          Gear.field(name, { type: :bool }, value)
        when "marks"
          list = value.is_a?(Array) ? value : [value]
          max = (spec["max_marks"] || 10).to_i
          raise ValidationError, "At most #{max} #{name}." if list.size > max

          list.map do |m|
            h = m.is_a?(Hash) ? m : { "text" => m.to_s }
            text = clean_text(h["text"] || h[:text], (spec["max_length"] || 120).to_i, name)
            { "text" => text, "part" => h["part"] || h[:part] }.compact.tap { |x| x["part"] = x["part"].to_s if x["part"] }
          end
        else
          clean_text(value, (spec["max_length"] || 60).to_i, name)
        end
      end

      def fmt_num(n) = n.to_f == n.to_f.round ? n.to_f.round.to_s : n.to_s

      # Player text: no colour codes, links, markers or control characters.
      def clean_text(value, max, name = "Text")
        s = value.to_s.gsub(/[\u0000-\u001f\u007f]/, " ").delete(MARK_CHARS).gsub(/[{}]/, "").squeeze(" ").strip
        raise ValidationError, "#{name.capitalize} can't be empty." if s.empty?
        raise ValidationError, "#{name.capitalize} is too long (at most #{max} characters)." if s.length > max

        s
      end

      # Checks a full set of attributes against a template: types, required
      # values, the template's rules, then content packs' validators.
      # Returns the attributes as stored.
      def validate!(e, attrs, tmpl = base_template(e))
        raise ValidationError, "There is no appearance template for this." unless tmpl

        out = {}
        attrs.each do |aid, v|
          spec = tmpl["attrs"][aid.to_s] or raise ValidationError, "#{aid.to_s.tr('_', ' ').capitalize} doesn't apply here."
          out[aid.to_s] = v.nil? ? nil : coerce(spec, aid.to_s, v)
        end
        full = base_attrs(e, tmpl).merge(out).compact
        tmpl["attrs"].each do |aid, spec|
          next unless spec["required"]

          missing = full[aid].nil? || (full[aid].respond_to?(:empty?) && full[aid].empty?)
          raise ValidationError, "#{(spec['name'] || aid.tr('_', ' ')).capitalize} is required." if missing
        end
        Array(tmpl["rules"]).each { |r| check_rule!(r, full) }
        @defs.hooks.fetch(:validators, []).each do |blk|
          why = YamiMUD.best_effort("appearance validator") { blk.call(e, full.dup.freeze, @engine.api) }
          raise ValidationError, why.to_s if why.is_a?(String) && !why.empty?
        end
        out
      end

      def check_rule!(r, full)
        cond = r["when"] || {}
        hit = cond.all? { |aid, want| Array(want).map { |w| w.to_s.downcase }.include?(full[aid].to_s.downcase) }
        return unless hit

        Array(r["require"]).each do |aid|
          raise ValidationError, (r["message"] || "#{aid.tr('_', ' ').capitalize} is required here.") if full[aid].nil? || full[aid] == []
        end
        forbid = r["forbid"]
        if forbid.is_a?(Hash)
          forbid.each do |aid, vals|
            next unless Array(vals).map { |w| w.to_s.downcase }.include?(full[aid].to_s.downcase)

            raise ValidationError, (r["message"] || "#{aid.tr('_', ' ').capitalize} can't be #{full[aid]} here.")
          end
        else
          Array(forbid).each do |aid|
            next if full[aid].nil? || full[aid] == []

            raise ValidationError, (r["message"] || "#{aid.tr('_', ' ').capitalize} isn't possible here.")
          end
        end
      end

      # Who may change an attribute of `e`: "player" (its player, any time),
      # "creation" (its player while unlocked: new characters, or the policy's
      # unlock flag), "staff" (builders for NPCs, admins for players), "none".
      def may_edit?(actor, e, spec, role)
        return true if role && Permissions.allowed?(role, e.is_a?(Character) ? "admin" : "build")
        return false unless actor.equal?(e)

        case spec["editable"]
        when "player" then true
        when "creation" then unlocked?(e)
        else false
        end
      end

      # Character creation: open until the player finishes ("appearance
      # done" locks it), or while staff set the policy's unlock flag.
      def unlocked?(e) = ((f = policy("unlock_flag")) && e.flag?(f)) || !data_of(e)["locked"]
    end
  end
end
