# frozen_string_literal: true

module YamiMUD
  module RPG
    # Classless skills (1.0.0, docs/SKILLS.md), built on the statistics.
    #
    # A skill is a statistic of scope "skill": its value is its
    # proficiency (base + permanent progression, modifiers on top), its
    # rank comes from a rank ladder, its changes go through the library's
    # transactions with their events, operation ids and persistence. What
    # already reads statistics by id (combat's weights, extraction's
    # "skill", companions' taming, vehicles' "skill:" requirements, the
    # gear conditions) reads skills without knowing they are skills. An
    # entity has a skill only once it has learned it, or while something
    # grants it access (equipment, a set, ascension, a pack's source, a
    # timed grant): the rest of the time it simply has no such statistic.
    #
    # On top of that this module keeps, per skill definition, its place in
    # a tree (parent, prerequisites: never circular), how it may be learned
    # and practised, the techniques it opens, its passive modifiers and
    # milestones; techniques (`skill_technique`) and trainers
    # (`skill_trainer`) are definitions of their own. Nothing here knows a
    # skill, a class, a school of magic or a weapon by name.
    module Skills
      METHODS = %w[trainer practice combat crafting gathering exploration training book scroll quest achievement faction
                   instructor equipment companion transformation script admin].freeze
      MODES = %w[auto trainer book quest equipment script].freeze
      KEYS = %w[parent prereqs requires stats scaling methods auto start grants practice unlocks passives specialization
                exclusive multiplier cap milestones mastery parent_share temporary_progress instructor].freeze
      PRACTICE_ON = %w[combat_hit combat_defense craft extract harvest treat explore technique custom].freeze
      PRACTICE_KEYS = %w[on xp fail_xp cooldown when event].freeze
      WHEN_KEYS = %w[weapon_categories weapon_tags weapon_classes action_kinds action_categories uses disciplines recipes
                     resources deposits categories terrains ranged defense techniques].freeze
      TEMP_PROGRESS = %w[none accumulate learn].freeze
      DEFAULT_POLICY = { "ladder" => nil, "max" => 1000.0, "multiplier" => 1.0, "temporary_progress" => "none",
                         "practice_cooldown" => 2.0, "practice_daily" => 500.0, "repeat_window" => 300.0, "repeat_decay" => 0.5,
                         "stat_ref" => 100.0, "temporary_stacking" => "highest", "out_of_play" => [],
                         "methods" => %w[trainer practice combat crafting gathering exploration training book scroll quest
                                         achievement faction instructor script admin] }.freeze
      EVENTS = %i[skill_learned skill_experience_gained skill_rank_advanced skill_mastery_achieved technique_unlocked
                  technique_learned technique_used skill_access_granted skill_access_removed specialization_learned training_completed].freeze

      module_function

      # -- saved state -------------------------------------------------------------------------

      def new_state = { "s" => {}, "k" => {}, "tg" => {}, "pd" => {} }

      def load_state(h)
        st = new_state
        return st unless h.is_a?(Hash)

        %w[s k].each do |k|
          (h[k].is_a?(Hash) ? h[k] : {}).each { |id, v| st[k][id.to_s] = v.is_a?(Hash) ? v.to_h { |a, b| [a.to_s, b] } : {} if ID.match?(id.to_s) }
        end
        (h["tg"].is_a?(Hash) ? h["tg"] : {}).each do |src, g|
          next unless g.is_a?(Hash) && g["s"].is_a?(Hash)

          sk = g["s"].select { |id, v| ID.match?(id.to_s) && v.is_a?(Numeric) }.to_h { |id, v| [id.to_s, v.to_f] }
          st["tg"][src.to_s] = { "s" => sk, "u" => g["u"].is_a?(Numeric) ? g["u"].to_f : nil } unless sk.empty?
        end
        (h["pd"].is_a?(Hash) ? h["pd"] : {}).each do |id, v|
          st["pd"][id.to_s] = [v[0].to_i, v[1].to_f] if v.is_a?(Array) && v.size == 2 && ID.match?(id.to_s)
        end
        st
      end

      def empty_state?(st) = st.all? { |_, v| v.empty? }
      def dump_state(st) = st.reject { |_, v| v.empty? }.transform_values { |v| copy(v) }
      def copy_state(st) = st.transform_values { |v| copy(v) }

      def copy(o)
        case o
        when Hash then o.to_h { |k, v| [k, copy(v)] }
        when Array then o.map { |v| copy(v) }
        else o
        end
      end

      def json(v)
        case v
        when Symbol then v.to_s
        when Hash then v.to_h { |k, x| [k.to_s, json(x)] }
        when Array then v.map { |x| json(x) }
        else v
        end
      end

      # -- definitions (Registry) -----------------------------------------------------------------

      def build_policy(h, problems, ladders)
        out = DEFAULT_POLICY.merge(json(h))
        %w[max multiplier practice_cooldown practice_daily repeat_window repeat_decay stat_ref].each do |k|
          out[k] = RPG.number(out[k], "skill_policy.#{k}")
          if out[k].negative?
            problems << "skill_policy: #{k} cannot be negative"
            out[k] = DEFAULT_POLICY[k]
          end
        end
        unless TEMP_PROGRESS.include?(out["temporary_progress"].to_s)
          problems << "skill_policy: temporary_progress is one of #{TEMP_PROGRESS.join(', ')}"
          out["temporary_progress"] = "none"
        end
        if out["ladder"] && !ladders.key?(out["ladder"].to_s)
          problems << "skill_policy: unknown rank ladder #{out['ladder']}"
          out["ladder"] = nil
        end
        out["methods"] = Array(out["methods"]).map(&:to_s) & METHODS
        out["out_of_play"] = Array(out["out_of_play"]).map(&:to_s)
        out
      rescue ValidationError => e
        problems << "skill_policy: #{e.message}"
        DEFAULT_POLICY.dup
      end

      def cond!(c, what)
        return if c.nil?
        raise ValidationError, "#{what} must be a condition (an object or a list)" unless c.is_a?(Hash) || c.is_a?(Array)
      end

      def mods!(list, what)
        raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

        list.each_with_index do |m, i|
          raise ValidationError, "#{what}[#{i}] must be an object" unless m.is_a?(Hash)
          raise ValidationError, "#{what}[#{i}] needs stat: or resource:" unless m["stat"] || m["resource"]

          op = (m["op"] || "add").to_s
          raise ValidationError, "#{what}[#{i}].op must be one of #{OPS.join(', ')}" unless OPS.include?(op)

          RPG.number(m["value"], "#{what}[#{i}].value")
        end
      end

      # A threshold: a value, or a rank name of the skill's ladder.
      def at!(v, what)
        return if v.is_a?(Numeric) || (v.is_a?(String) && !v.strip.empty?)

        raise ValidationError, "#{what} is a value or a rank name"
      end

      # A statistic's "skill" field, checked (references to other skills
      # are checked once they are all built: check_graph!).
      def check_skill!(id, raw, reg)
        h = json(raw)
        raise ValidationError, "skill must be an object" unless h.is_a?(Hash)

        bad = h.keys - KEYS
        raise ValidationError, "skill: unknown fields #{bad.join(', ')} (fields: #{KEYS.join(', ')})" unless bad.empty?

        RPG.id!(h["parent"], "skill.parent") if h["parent"]
        raise ValidationError, "skill.parent: a skill is not its own parent" if h["parent"] == id
        (h["prereqs"] || {}).each { |k, v| RPG.id!(k, "skill.prereqs") && RPG.number(v, "skill.prereqs.#{k}") }
        cond!(h["requires"], "skill.requires")
        %w[stats scaling].each do |k|
          (h[k] || {}).each { |st, v| RPG.id!(st, "skill.#{k}") && RPG.number(v, "skill.#{k}.#{st}") }
        end
        if h["methods"]
          bad = Array(h["methods"]).map(&:to_s) - METHODS
          raise ValidationError, "skill.methods: unknown #{bad.join(', ')} (#{METHODS.join(', ')})" unless bad.empty?
        end
        %w[start multiplier cap parent_share].each { |k| RPG.number(h[k], "skill.#{k}") if h.key?(k) }
        at!(h["mastery"], "skill.mastery") if h.key?("mastery")
        raise ValidationError, "skill.parent_share is 0-1" if h["parent_share"] && !h["parent_share"].to_f.between?(0, 1)
        if h["temporary_progress"] && !TEMP_PROGRESS.include?(h["temporary_progress"])
          raise ValidationError, "skill.temporary_progress is one of #{TEMP_PROGRESS.join(', ')}"
        end
        Array(h["grants"]).each_with_index do |g, i|
          raise ValidationError, "skill.grants[#{i}] is {on: quest|achievement, id:}" unless g.is_a?(Hash) && %w[quest achievement].include?(g["on"]) && g["id"]
        end
        Array(h["practice"]).each_with_index do |r, i|
          w = "skill.practice[#{i}]"
          raise ValidationError, "#{w} must be an object" unless r.is_a?(Hash)

          bad = r.keys - PRACTICE_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "#{w}.on is one of #{PRACTICE_ON.join(', ')}" unless PRACTICE_ON.include?(r["on"].to_s)
          raise ValidationError, "#{w}: custom practice names its event" if r["on"] == "custom" && !r["event"]

          %w[xp fail_xp cooldown].each { |k| RPG.number(r[k], "#{w}.#{k}").negative? && raise(ValidationError, "#{w}.#{k} cannot be negative") if r.key?(k) }
          bad = (r["when"] || {}).keys - WHEN_KEYS
          raise ValidationError, "#{w}.when: unknown fields #{bad.join(', ')} (#{WHEN_KEYS.join(', ')})" unless bad.empty?
        end
        Array(h["unlocks"]).each_with_index do |u, i|
          raise ValidationError, "skill.unlocks[#{i}] needs an id" unless u.is_a?(Hash) && u["id"]

          RPG.id!(u["id"], "skill.unlocks[#{i}].id")
          at!(u["at"] || 0, "skill.unlocks[#{i}].at")
          raise ValidationError, "skill.unlocks[#{i}].mode is one of #{MODES.join(', ')}" if u["mode"] && !MODES.include?(u["mode"])
        end
        Array(h["passives"]).each_with_index do |pa, i|
          raise ValidationError, "skill.passives[#{i}] must be an object" unless pa.is_a?(Hash)

          at!(pa["at"] || 0, "skill.passives[#{i}].at")
          mods!(pa["mods"] || [], "skill.passives[#{i}].mods")
        end
        Array(h["milestones"]).each_with_index do |m, i|
          raise ValidationError, "skill.milestones[#{i}] needs at" unless m.is_a?(Hash) && m.key?("at")

          at!(m["at"], "skill.milestones[#{i}].at")
        end
        if (ins = h["instructor"])
          raise ValidationError, "skill.instructor is {min:, share:, xp:}" unless ins.is_a?(Hash)

          %w[min share xp cooldown].each { |k| RPG.number(ins[k], "skill.instructor.#{k}") if ins.key?(k) }
        end
        RPG.id!(h["exclusive"], "skill.exclusive") if h["exclusive"]
        _ = reg
        h.freeze
      end

      # Skills whose parent or prerequisites are missing or circular are
      # left out (each reported): the tree a game publishes is always a tree.
      def check_graph!(stats, _categories, problems)
        skills = stats.select { |_, st| st.skill? }
        return stats if skills.empty?

        drop = {}
        skills.each do |id, st|
          refs = [st.skill["parent"], *(st.skill["prereqs"] || {}).keys].compact.uniq
          refs.each do |r|
            next if skills.key?(r)

            problems << "statistic #{id}: skill #{st.skill['parent'] == r ? 'parent' : 'prerequisite'} #{r} is not a skill"
            drop[id] = true
          end
        end
        edges = skills.to_h { |id, st| [id, [st.skill["parent"], *(st.skill["prereqs"] || {}).keys].compact.uniq] }
        state = {}
        stack = []
        visit = lambda do |n|
          return if state[n] == :done
          if state[n] == :open
            cycle = stack[stack.index(n)..] + [n]
            problems << "skills: circular dependency #{cycle.join(' -> ')}"
            cycle.each { |c| drop[c] = true }
            return
          end
          state[n] = :open
          stack << n
          Array(edges[n]).each { |m| visit.(m) if edges.key?(m) }
          stack.pop
          state[n] = :done
        end
        edges.each_key { |n| visit.(n) }
        # (whatever leans on a dropped skill goes too)
        loop do
          more = skills.keys.select { |id| !drop[id] && edges[id].any? { |r| drop[r] } }
          break if more.empty?

          more.each do |id|
            drop[id] = true
            problems << "statistic #{id}: depends on a skill that was left out"
          end
        end
        stats.reject { |id, _| drop[id] }.freeze
      end

      def children_of(skills)
        out = {}
        skills.each_value { |st| (out[st.skill["parent"]] ||= []) << st.id if st.skill["parent"] }
        out.transform_values(&:freeze).freeze
      end

      def build_technique(id, a, index, reg)
        RPG.id!(id, "id")
        a = json(a)
        skills = (a["skills"] || {}).to_h do |sid, v|
          raise ValidationError, "skills: #{sid} is not a skill" unless reg.skills&.key?(sid.to_s)

          at!(v, "skills.#{sid}")
          [sid.to_s, v]
        end
        any = Array(a["any_skills"]).map do |alt|
          raise ValidationError, "any_skills is a list of {skill => value}" unless alt.is_a?(Hash)

          alt.to_h { |sid, v| reg.skills&.key?(sid.to_s) || raise(ValidationError, "any_skills: #{sid} is not a skill"); [sid.to_s, v] }
        end
        cond!(a["requires"], "requires")
        cond!(a["learn_requires"], "learn_requires")
        mode = (a["mode"] || "auto").to_s
        raise ValidationError, "mode is one of #{MODES.join(', ')}" unless MODES.include?(mode)

        effects = effects!(a["effects"], "effects")

        Technique.new(id: id, name: (a["name"] || id.tr("_", " ").split.map(&:capitalize).join(" ")).to_s[0, 60],
                      kind: (a["kind"] || "technique").to_s, description: a["description"].to_s[0, 2000], skills: skills.freeze,
                      any_skills: any.freeze, requires: a["requires"], mode: mode, action: a["action"]&.to_s,
                      quest: a["quest"]&.to_s, equipment: a["equipment"], order: (a["order"] || index).to_i, origin: a["origin"],
                      effects: effects, hint: a["hint"]&.to_s&.[](0, 160), learn_requires: a["learn_requires"]).freeze
      end

      EFFECT_TO = %w[self target allies].freeze

      # What a technique does when its combat action completes (besides
      # what the action itself does): restore a resource, apply a timed
      # modifier, or set a combat state, on the user, the target or the
      # user's allies here. Amounts scale with statistics and skills.
      #   {"restore": "health", "amount": 8, "scale": {"restoration": 0.02}, "to": "allies"}
      #   {"modifier": {"stat": "durability", "op": "add", "value": 3, "duration": 20}, "to": "self"}
      #   {"state": "guarding", "duration": 8}
      def effects!(list, what)
        return [].freeze if list.nil?
        raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

        list.each_with_index.map do |x, i|
          w = "#{what}[#{i}]"
          raise ValidationError, "#{w} must be an object" unless x.is_a?(Hash)

          kinds = %w[restore modifier state].select { |k| x.key?(k) }
          raise ValidationError, "#{w} needs exactly one of restore, modifier, state" unless kinds.size == 1

          bad = x.keys - %w[restore modifier state amount scale to duration message]
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "#{w}.to is one of #{EFFECT_TO.join(', ')}" if x["to"] && !EFFECT_TO.include?(x["to"].to_s)

          RPG.number(x["amount"], "#{w}.amount") if x.key?("amount")
          (x["scale"] || {}).each { |k, v| RPG.id!(k, "#{w}.scale") && RPG.number(v, "#{w}.scale.#{k}") }
          RPG.number(x["duration"], "#{w}.duration") if x.key?("duration")
          if x["modifier"]
            m = x["modifier"]
            raise ValidationError, "#{w}.modifier needs stat or resource and value" unless m.is_a?(Hash) && (m["stat"] || m["resource"]) && m.key?("value")

            mods!([m], "#{w}.modifier")
          end
          RPG.id!(x["restore"], "#{w}.restore") if x["restore"]
          RPG.id!(x["state"], "#{w}.state") if x["state"]
          x.freeze
        end.freeze
      end

      # A skill's "unlocks" are techniques of their own (the skill at the
      # value or rank given, AND the unlock's other needs).
      # Rank names used as thresholds must be ranks of the skill's ladder.
      def check_thresholds!(reg, problems)
        check = lambda do |what, sid, at|
          next unless at.is_a?(String) && !at.match?(/\A\s*\d+(\.\d+)?\s*\z/)

          st = reg.skill(sid) or next
          ladder = reg.ladder_for(st)
          next if ladder&.ranks&.any? { |n, _| n.casecmp?(at) }

          problems << "#{what}: #{st.name} has no rank #{at}#{ladder ? '' : ' (it has no rank ladder)'}"
        end
        reg.techniques.each_value do |t|
          t.skills.each { |sid, at| check.call("technique #{t.id}", sid, at) }
          t.any_skills.each { |alt| alt.each { |sid, at| check.call("technique #{t.id}", sid, at) } }
        end
        reg.skills.each_value do |st|
          Array(st.skill["passives"]).each { |p| check.call("skill #{st.id} passive", st.id, p["at"]) }
          Array(st.skill["milestones"]).each { |m| check.call("skill #{st.id} milestone", st.id, m["at"]) }
          check.call("skill #{st.id} mastery", st.id, st.skill["mastery"])
        end
      end

      def add_unlocks(techniques, skills, problems)
        out = techniques.dup
        skills.each_value do |st|
          Array(st.skill["unlocks"]).each_with_index do |u, i|
            tid = u["id"]
            if out.key?(tid)
              t = out[tid]
              next if t.skills.key?(st.id)

              out[tid] = t.dup.tap { |x| x.skills = t.skills.merge(st.id => u["at"] || 0).freeze }.freeze
              next
            end
            out[tid] = Technique.new(id: tid, name: (u["name"] || tid.tr("_", " ").split.map(&:capitalize).join(" ")).to_s[0, 60],
                                     kind: (u["kind"] || "technique").to_s, description: u["description"].to_s,
                                     skills: { st.id => u["at"] || 0 }.merge((u["skills"] || {}).to_h { |k, v| [k.to_s, v] }).freeze,
                                     any_skills: Array(u["any_skills"]).freeze, requires: u["requires"], mode: (u["mode"] || "auto").to_s,
                                     action: u["action"]&.to_s, quest: u["quest"]&.to_s, equipment: u["equipment"],
                                     order: (u["order"] || (out.size + i)).to_i, origin: st.origin,
                                     effects: effects!(u["effects"], "unlocks[#{i}].effects")).freeze
          rescue StandardError => e
            problems << "statistic #{st.id}: unlocks[#{i}]: #{e.message}"
          end
        end
        out.delete_if do |_, t|
          next false unless t.skills.empty? && t.any_skills.empty? && t.requires.nil?

          problems << "skill_technique #{t.id}: needs skills, any_skills or requires (or a skill that unlocks it)"
          true
        end
        out.each_value do |t|
          (t.skills.keys + t.any_skills.flat_map(&:keys)).each do |sid|
            problems << "skill_technique #{t.id}: #{sid} is not a skill" unless skills.key?(sid)
          end
        end
        out.sort_by { |_, t| [t.order, t.id] }.to_h.freeze
      end

      def build_trainer(id, a, index, reg)
        RPG.id!(id, "id")
        a = json(a)
        skills = (a["skills"] || {}).to_h do |sid, spec|
          raise ValidationError, "skills: #{sid} is not a skill" unless reg.skills&.key?(sid.to_s)

          spec = {} if spec == true
          raise ValidationError, "skills.#{sid} is {max:, xp:, fee:, materials:, requires:}" unless spec.is_a?(Hash)

          %w[max xp min].each { |k| RPG.number(spec[k], "skills.#{sid}.#{k}") if spec.key?(k) }
          cond!(spec["requires"], "skills.#{sid}.requires")
          [sid.to_s, spec.freeze]
        end
        techs = Array(a["techniques"]).map(&:to_s)
        techs.each { |t| raise ValidationError, "techniques: unknown #{t}" unless reg.techniques&.key?(t) }
        cond!(a["requires"], "requires")
        raise ValidationError, "teaches nothing (skills, techniques)" if skills.empty? && techs.empty?

        Trainer.new(id: id, name: (a["name"] || id.tr("_", " ").capitalize).to_s[0, 60], npcs: Array(a["npcs"]).map(&:to_s).freeze,
                    skills: skills.freeze, techniques: techs.freeze, requires: a["requires"], fee: a["fee"],
                    materials: a["materials"], order: (a["order"] || index).to_i, origin: a["origin"]).freeze
      end
    end
  end
end
