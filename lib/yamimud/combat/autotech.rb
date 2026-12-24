# frozen_string_literal: true

module YamiMUD
  module Combat
    # (1.0.16) Automatic techniques: a player chooses techniques to be used
    # for them in a fight, in an order, when conditions hold and resources
    # allow. Each is used exactly as if typed: the combat system's own
    # automatic attack, when it comes round (the fighter idle, in a fight,
    # able), asks here first, and the action goes through Combat#act with
    # every validation, cost, cooldown and timing; nothing here computes
    # damage or skips a check. With nothing usable, the basic attack goes on.
    #
    # Never: outside a fight (the automatic attack only runs in one), against
    # anyone not already fighting them, for a player not connected, with a
    # technique they cannot use now, below their reserves (unless an entry
    # may), an ultimate (content's `automation: permission`) without
    # 'autotech ultimates on', anything content marks `automation: never` or
    # the game restricts.
    #
    # Kept on the character ("autotech"): { "on", "ultimates", "announce",
    # "reserves" => { resource => percent }, "entries" => [{ "id" (the
    # action's), "on", "priority", "target", "when" (the condition's
    # words), "refresh", "override" }] }. Runtime (last use, a failure's
    # pause) is in memory: never a scheduled action, never saved.
    class AutoTech
      TARGETS = {
        "opponent" => :enemy, "self" => :ally, "companion" => :ally, "party.lowest_hp" => :ally,
        "enemy.highest_threat" => :enemy, "enemy.lowest_hp" => :enemy, "enemy.nearest" => :enemy, "leader.target" => :enemy,
        "owner" => :ally # (a companion's: its owner)
      }.freeze
      TARGET_WORDS = { "target" => "opponent", "current" => "opponent", "me" => "self", "pet" => "companion",
                       "party" => "party.lowest_hp", "ally" => "party.lowest_hp", "threat" => "enemy.highest_threat",
                       "weakest" => "enemy.lowest_hp", "nearest" => "enemy.nearest", "leader" => "leader.target" }.freeze
      TARGET_NAMES = { "opponent" => "Current opponent", "self" => "Self", "companion" => "Companion",
                       "party.lowest_hp" => "Lowest-health ally", "enemy.highest_threat" => "Highest-threat enemy",
                       "enemy.lowest_hp" => "Weakest enemy", "enemy.nearest" => "Nearest enemy", "leader.target" => "Leader's target",
                       "owner" => "Its owner", nil => "Its own" }.freeze
      Entry = Struct.new(:id, :on, :priority, :target, :when, :refresh, :override, keyword_init: true)

      attr_reader :engine, :rules

      def initialize(engine)
        @engine = engine
        @rules = Rules.new(self)
        @last = {}    # [entity id, action id] => clock time used
        @failed = {}  # [entity id, action id] => clock time it last failed
        @defended = {} # entity id => [kind, clock time]
        @subscribed = false
      end

      def combat = @engine.combat
      def config(key, default) = @engine.config["combat.autotech.#{key}"].then { |v| v.nil? ? default : v }
      def permitted? = config("enabled", true) && combat&.enabled?
      def max_entries = config("max_entries", 10).to_i
      def retry_after = config("retry", 4).to_f
      def now = combat.clock_now

      def subscribe!
        return if @subscribed

        @subscribed = true
        @engine.events.subscribe(:combat_defense_succeeded, owner: :autotech) do |e|
          o = e[:outcome]
          @defended[o.defender.id] = [o.defense.to_s, now] if o&.defender
        end
        # (1.0.18) Char.Techniques again when what it says changes: a
        # technique learned or unlocked, a cooldown begun (clients count it
        # down themselves), cooldowns cleared by staff.
        # A cooldown begun only marks the player: the combat system's
        # protocol flush sends one update however many actions finished.
        @engine.events.subscribe(:combat_action_completed, owner: :autotech) do |e|
          a = e[:act]
          actor = e[:actor]
          c = actor.is_a?(Character) ? actor : combat.controller_of(actor)
          (@techs_due ||= {}.compare_by_identity)[c] = true if a && c.is_a?(Character) && a.defn["cooldown"].to_f.positive?
        end
        %i[technique_learned technique_unlocked staff_restored].each do |ev|
          @engine.events.subscribe(ev, owner: :autotech) { |e| send_techniques(e[:entity]) if e[:entity].is_a?(Character) }
        end
      end

      # -- data ---------------------------------------------------------------------------------------------

      # The character's settings, filled in for anything an older save lacks.
      def data(char)
        # (a copy: what is stored with the character is frozen)
        h = char["autotech"].is_a?(Hash) ? JSON.parse(JSON.generate(char["autotech"])) : {}
        {
          "on" => h["on"] == true, "ultimates" => h["ultimates"] == true, "announce" => h.key?("announce") ? h["announce"] != false : config("announce", true),
          "reserves" => (config("default_reserves", {}) || {}).merge(h["reserves"].is_a?(Hash) ? h["reserves"] : {}).transform_values(&:to_f),
          "entries" => normal_entries(h["entries"]),
          "companions" => (h["companions"].is_a?(Hash) ? h["companions"] : {}).transform_values { |c| normal_companion(c) },
          "profile" => h["profile"].is_a?(String) ? h["profile"] : nil,
          "profiles" => h["profiles"].is_a?(Hash) ? h["profiles"] : {}
        }
      end

      def normal_entries(list) = Array(list).select { |x| x.is_a?(Hash) && x["id"] }.map { |x| normal_entry(x) }.sort_by { |x| [x["priority"], x["id"]] }

      # A companion's own list (kept on its owner, by the companion's id).
      def normal_companion(c)
        c = {} unless c.is_a?(Hash)
        { "on" => c["on"] == true, "entries" => normal_entries(c["entries"]) }
      end

      def normal_entry(x)
        { "id" => x["id"].to_s, "on" => x["on"] != false, "priority" => x["priority"].to_i.clamp(1, 99),
          "target" => TARGETS.key?(x["target"]) ? x["target"] : nil, "when" => x["when"].to_s.strip.empty? ? nil : x["when"].to_s,
          "refresh" => x["refresh"] == true, "override" => x["override"] == true }
      end

      def write(char, d)
        char["autotech"] = d
        @engine.world.mark_dirty(char)
        d
      end

      def update(char)
        d = data(char)
        yield d
        d["entries"] = d["entries"].sort_by { |x| [x["priority"], x["id"]] }
        write(char, d)
      end

      def entry(d, action_id) = d["entries"].find { |x| x["id"] == action_id }

      # -- choosing -----------------------------------------------------------------------------------------

      # Called by the combat system's automatic attack. True when a
      # technique was used (the basic attack then waits its turn).
      def try!(actor, target)
        char = actor
        return false unless permitted? && char.is_a?(Character) && char.session && !char.linkdead?

        d = data(char)
        return false unless d["on"] && !d["entries"].empty?

        subscribe!
        d["entries"].each do |e|
          st, defn, t = judge(char, d, e, target)
          next unless st == :ready

          begin
            combat.act(char, defn.id, target: t, by: :auto, data: { autotech: true })
            @last[[char.id, defn.id]] = now
            @failed.delete([char.id, defn.id])
            char.send_text("{dim}[auto]{x} #{defn.name}#{t && !t.equal?(char) ? " {dim}at #{t.pn}{x}" : ''}") if d["announce"]
            return true
          rescue ValidationError, RPG::InsufficientResource => ex
            @failed[[char.id, defn.id]] = now
            diag(char, defn, ex.message)
            next
          end
        end
        false
      end

      # (1.0.16) A companion's automatic techniques, from its owner's
      # settings for it: its own resources, cooldowns and checks (Combat#act
      # on the companion). The owner must be connected; the companion's
      # behavior mode still decides whether it fights at all (a passive
      # companion makes no automatic attack).
      def try_companion!(comp, target)
        return false unless permitted?
        return false unless @engine.respond_to?(:companions) && @engine.companions.respond_to?(:companion?) && @engine.companions.companion?(comp)

        owner = @engine.companions.owner_of(comp)
        return false unless owner.is_a?(Character) && owner.session

        d = data(owner)
        cd = d["companions"][comp.id] or return false
        return false unless cd["on"] && !cd["entries"].empty?

        subscribe!
        cd["entries"].each do |e|
          st, defn, t = judge(comp, d, e, target, owner: owner)
          next unless st == :ready

          begin
            combat.act(comp, defn.id, target: t, by: :auto, data: { autotech: true })
            @last[[comp.id, defn.id]] = now
            @failed.delete([comp.id, defn.id])
            owner.send_text("{dim}[auto]{x} #{comp.pn}: #{defn.name}") if d["announce"] && owner.room&.equal?(comp.room)
            return true
          rescue ValidationError, RPG::InsufficientResource => ex
            @failed[[comp.id, defn.id]] = now
            diag(comp, defn, ex.message)
            next
          end
        end
        false
      end

      # What a companion can be told to use: its techniques (actions that
      # are a technique of its, not the basic ones).
      # A companion's own techniques: its kind's actions and those its
      # abilities give it now (a cooperative one only beside its owner),
      # never another companion's.
      def companion_candidates(comp)
        own = companion_own(comp)
        combat.usable_actions(comp).select { |x| own.include?(x.id.to_s) }.reject { |x| x["auto"] || x["category"].to_s.end_with?("basic_attack") }
      end

      def companion_own(comp)
        list = Array(combat.send(:proto_combat, comp)["actions"]).map(&:to_s)
        list + Array(combat.send(:ext_value, :extra_actions, comp)).map(&:to_s)
      rescue StandardError
        []
      end

      # [status, definition, target] for one entry. Status: :ready,
      # :disabled, :gone, :restricted, :ultimate, :unavailable, :cooldown,
      # :resting (a failure's pause), :conditions, :target, :active,
      # :resources, :reserve, :invalid (the check refused: range, weapon...).
      def judge(char, d, e, current = nil, dry: true, outside: false, owner: nil)
        defn = combat.defs.get(:action, e["id"]) or return [:gone, nil, nil]
        return [:disabled, defn, nil] unless e["on"]
        return [:restricted, defn, nil] if restricted?(defn)
        return [:ultimate, defn, nil] if defn["automation"].to_s == "permission" && !d["ultimates"]

        why = if owner # a companion: its own techniques
                next_why = companion_own(char).include?(defn.id.to_s) ? nil : "not one of its techniques now"
                next_why || (@engine.rpg.respond_to?(:technique_check) ? @engine.rpg.technique_check(char, defn.id) : nil)
              else
                @engine.shortcuts.usable?(char, defn)
              end
        return [:unavailable, defn, why] if why
        return [:cooldown, defn, combat.cooldown_left(char, defn)] if combat.cooldown_left(char, defn).positive?
        return [:resting, defn, nil] if (f = @failed[[char.id, defn.id]]) && now - f < retry_after
        return [:ready, defn, nil] if outside # (conditions and targets are a fight's)
        return [:conditions, defn, nil] if e["when"] && !@rules.holds?(e["when"], char, current)

        t = pick_target(char, defn, e["target"], current)
        return [:target, defn, nil] if t == :none
        return [:target, defn, nil] if t && pvp_barred?(char, t)
        return [:active, defn, t] if !e["refresh"] && already?(defn, t || char)

        if dry
          # (1.0.18) a companion keeps the owner's reserves back from its own pools
          st, why = dry_run(char, defn, t, d, e)
          return [st, defn, why || t] if st
        end
        [:ready, defn, t]
      end

      def restricted?(defn)
        defn["automation"].to_s == "never" || Array(config("restricted", [])).map(&:to_s).include?(defn.id)
      end

      # (1.0.18) PvP off: never at a combatant another player stands
      # behind: their character, what they control, their companion. The
      # acting side is its player too (a companion's owner).
      def pvp_barred?(char, t)
        return false if config("pvp", true)

        them = player_behind(t)
        them.is_a?(Character) && !them.equal?(player_behind(char))
      end

      def player_behind(e)
        return e if e.is_a?(Character)

        c = combat.controller_of(e)
        return c if c.is_a?(Character)

        cs = @engine.respond_to?(:companions) ? @engine.companions : nil
        o = cs&.companion?(e) ? cs.owner_of(e) : nil
        o.is_a?(Character) ? o : nil
      rescue StandardError
        nil
      end

      # (1.0.18) Where an automatic area attack lands, only those already
      # fighting the user's side, never one barred by the PvP setting: an
      # area pattern alone could reach someone not in the fight (and so
      # start one) or another player's companion.
      def impact_allowed?(act, c)
        user = act.actor
        side = [user, player_behind(user)].compact.uniq
        return false unless side.any? { |s| combat.opponents(s).any? { |b| b.equal?(c) } }

        !pvp_barred?(user, c)
      end

      # A state it sets that the target has already (a buff not to refresh).
      def already?(defn, t)
        sid = defn["sets_state"] or return false
        combat.states(t).key?(sid.to_s)
      rescue StandardError
        false
      end

      # Every check the real use makes, without using it; then the reserves.
      def dry_run(char, defn, t, d, e)
        a = Act.new(id: "dry", seq: 0, defn: defn, actor: char, declared: now, controller: char)
        a.targets = t ? [t] : []
        a.data = { by: :auto, dry: true }
        begin
          combat.send(:validate!, a, declaring: true)
        rescue ValidationError => ex
          return [:invalid, ex.message]
        end
        costs = combat.send(:action_costs, a)
        rpg = @engine.rpg
        costs.each do |(ent, r), n|
          next unless ent.equal?(char)

          cur = rpg.resource_value(char, r).to_f
          return :resources if cur < n

          pct = d["reserves"][r.to_s].to_f
          next unless pct.positive? && !e["override"]

          max = rpg.resource_max(char, r).to_f
          return :reserve if max.positive? && (cur - n) < max * pct / 100.0
        end
        nil
      end

      # -- targets ------------------------------------------------------------------------------------------

      # Whom the action is for (an entity), nil (the action's own: an area,
      # or itself), or :none (nobody fits: never a new fight).
      def kind_of(defn)
        case defn["auto_target"].to_s
        when "enemy" then return :enemy
        when "ally", "self" then return :ally
        when "area" then return :area
        end
        return :ally if %w[defense utility].include?(defn["kind"].to_s) && !hostile_effects?(defn)

        :enemy
      end

      def hostile_effects?(defn) = defn["kind"].to_s == "attack" || Array(defn["damage"]).any?

      # Those fighting it here or a room away. (1.0.18) Unreachable (no
      # distance) is not near.
      def enemies(char)
        combat.opponents(char).select do |b|
          next true if b.room && char.room && b.room.equal?(char.room)

          d = combat.distance_rooms(char, b)
          !d.nil? && d <= 1
        end
      end

      def pick_target(char, defn, pref, current)
        kind = kind_of(defn)
        # an area: its own pattern, only with someone to fight that it may
        # hit (where it lands, impact_allowed? decides each one)
        return(enemies(char).any? { |b| !pvp_barred?(char, b) } ? nil : :none) if kind == :area
        pref ||= kind == :enemy ? "opponent" : nil
        return nil if pref.nil? # its own targeting (itself)
        return :none if TARGETS[pref] != kind # (a heal at an enemy: never)
        return :none if defn["auto_target"].to_s == "self" && pref != "self"

        foes = combat.opponents(char)
        case pref
        when "opponent" then current && foes.include?(current) ? current : :none
        when "self" then char
        when "owner"
          o = @engine.respond_to?(:companions) ? @engine.companions.owner_of(char) : nil
          o && o.room&.equal?(char.room) ? o : :none
        when "companion"
          c = companions_here(char).min_by { |x| pct(x, :health) }
          c || :none
        when "party.lowest_hp"
          (allies_here(char) + [char]).min_by { |x| pct(x, :health) }
        when "enemy.highest_threat"
          eng = combat.engagement_of(char)
          foes.max_by { |b| [(eng&.threat&.dig(b, char) || 0.0), -b.id.hash] } || :none
        when "enemy.lowest_hp" then foes.min_by { |b| [pct(b, :health), b.id] } || :none
        when "enemy.nearest" then foes.min_by { |b| [combat.distance_rooms(char, b) || 99, b.id] } || :none
        when "leader.target"
          lead = party_leader(char)
          lt = lead && !lead.equal?(char) ? lead.fighter&.target : nil
          lt && foes.include?(lt) ? lt : :none
        else :none
        end
      end

      def companions_here(char)
        return [] unless @engine.respond_to?(:companions)

        Array(YamiMUD.best_effort("autotech: companions") { @engine.companions.companions_of(char) })
          .select { |c| c.room && c.room.equal?(char.room) && combat.alive?(c) }
      end

      def allies_here(char)
        out = companions_here(char)
        ps = @engine.respond_to?(:parties) ? @engine.parties : nil
        if ps && (p = ps.party_of(char))
          out += ps.present_chars(p).select { |m| !m.equal?(char) && m.room&.equal?(char.room) && combat.alive?(m) }
        end
        out
      end

      def party_leader(char)
        ps = @engine.respond_to?(:parties) ? @engine.parties : nil
        p = ps&.party_of(char) or return nil
        m = p.leader or return nil
        ps.char_of(m)
      end

      def pct(e, res)
        rpg = @engine.rpg
        max = rpg.resource_max(e, res).to_f
        max.positive? ? rpg.resource_value(e, res).to_f * 100.0 / max : 100.0
      rescue StandardError
        100.0
      end

      def defended_recently?(char, kind)
        k, at = @defended[char.id]
        return false unless at && now - at <= 3.0

        kind == "defense" || k == kind
      end

      def last_used(char, id) = @last[[char.id, id]]

      # -- profiles (rotations) -----------------------------------------------------------------------------

      # What a profile keeps: the list, reserves, ultimates and the
      # companions' lists. Never cooldowns or anything a fight is doing.
      PROFILE_KEYS = %w[entries reserves ultimates companions].freeze
      PROFILE_NAME = /\A[a-z0-9][a-z0-9 '-]{0,23}\z/i

      def max_profiles = config("max_profiles", 8).to_i
      def profile_key(name) = name.to_s.strip.downcase.gsub(/\s+/, " ")

      def profile_names(char) = data(char)["profiles"].values.map { |p| p["name"].to_s }.sort

      # A rotation by its name, or by the start of it when only one starts
      # so; two that do are named back, never guessed between. exact: the
      # whole name only (deleting).
      def find_profile(d, name, exact: false)
        k = profile_key(name)
        return d["profiles"][k] if d["profiles"][k] || exact || k.empty?

        hits = d["profiles"].select { |kk, _| kk.start_with?(k) }.values
        return hits.first if hits.size <= 1

        raise ValidationError, "'#{name}' could be #{hits.map { |x| x['name'] }.sort.join(' or ')}: give more of the name."
      end

      def snapshot(d) = PROFILE_KEYS.to_h { |k| [k, JSON.parse(JSON.generate(d[k]))] }

      def save_profile(char, name, create: false)
        raise ValidationError, "A rotation's name is 1 to 24 letters, digits, spaces, hyphens or apostrophes." unless PROFILE_NAME.match?(name.to_s.strip)

        k = profile_key(name)
        d = data(char)
        raise ValidationError, "You have a rotation called #{d['profiles'][k]['name']} already ('rotation save #{name}' replaces it)." if create && d["profiles"][k]
        raise ValidationError, "You have #{max_profiles} rotations already ('rotation delete <name>')." if !d["profiles"][k] && d["profiles"].size >= max_profiles

        update(char) do |x|
          x["profiles"][k] = snapshot(x).merge("name" => name.to_s.strip)
          x["profile"] = name.to_s.strip
        end
      end

      # A profile becomes the settings in use. Cooldowns, a failure's pause
      # and whatever is under way are untouched: switching never resets
      # anything a fight keeps.
      def load_profile(char, name)
        d = data(char)
        p = find_profile(d, name) or raise ValidationError, "You have no rotation called #{name}."
        update(char) do |x|
          PROFILE_KEYS.each { |k| x[k] = JSON.parse(JSON.generate(p[k])) unless p[k].nil? }
          x["entries"] = normal_entries(x["entries"])
          x["companions"] = (x["companions"] || {}).transform_values { |c| normal_companion(c) }
          x["profile"] = p["name"]
        end
        p
      end

      def delete_profile(char, name)
        d = data(char)
        p = find_profile(d, name, exact: true) or raise ValidationError, "You have no rotation called #{name} (deleting takes its whole name)."
        update(char) do |x|
          x["profiles"].delete(profile_key(p["name"]))
          x["profile"] = nil if x["profile"].to_s.casecmp?(p["name"])
        end
        p
      end

      def rename_profile(char, old, new)
        raise ValidationError, "A rotation's name is 1 to 24 letters, digits, spaces, hyphens or apostrophes." unless PROFILE_NAME.match?(new.to_s.strip)

        d = data(char)
        p = find_profile(d, old) or raise ValidationError, "You have no rotation called #{old}."
        raise ValidationError, "You have a rotation called #{new} already." if d["profiles"][profile_key(new)] && profile_key(new) != profile_key(p["name"])

        update(char) do |x|
          was = x["profiles"].delete(profile_key(p["name"]))
          x["profiles"][profile_key(new)] = was.merge("name" => new.to_s.strip)
          x["profile"] = new.to_s.strip if x["profile"].to_s.casecmp?(p["name"])
        end
        p["name"]
      end

      # -- clients (GMCP Char.Autotech) ----------------------------------------------------------------------

      def payload(char)
        d = data(char)
        cur = char.respond_to?(:fighter) ? char.fighter&.target : nil
        sc = @engine.shortcuts
        {
          "on" => d["on"], "profile" => d["profile"], "profiles" => profile_names(char), "ultimates" => d["ultimates"],
          "reserves" => d["reserves"].transform_values(&:round),
          "entries" => d["entries"].map do |e|
            defn = combat.defs.get(:action, e["id"])
            st, _, extra = judge(char, d, e, cur, dry: !cur.nil?, outside: cur.nil?)
            { "name" => defn ? defn.name : "(gone)", "alias" => defn ? (sc.own(char).select { |_, v| v == defn.id }.keys + sc.defaults_of(defn.id)).first : nil,
              "priority" => e["priority"], "enabled" => e["on"], "condition" => e["when"], "target" => e["target"] || "default",
              "status" => st.to_s, "status_text" => status_word(st, extra),
              "cooldown" => defn ? combat.cooldown_left(char, defn).ceil : 0 }
          end
        }
      end

      def send_protocol(char, force: false)
        s = char.respond_to?(:session) ? char.session : nil
        return unless s && config("gmcp", true) && s.respond_to?(:gmcp)
        return unless Session.wants_gmcp?(s, "Char.Autotech")

        data = payload(char)
        @sent ||= {}
        return if !force && @sent[char.id] == data

        @sent[char.id] = data
        s.gmcp("Char.Autotech", data)
      end

      # The techniques a player knows, with their shortcuts (GMCP
      # Char.Techniques): sent on entering the game and after any change
      # to shortcuts or automatic techniques.
      # Asked of the session first: nothing is built for a client that would
      # not read it (1.0.18: the list can run to hundreds of techniques).
      def send_techniques(char)
        subscribe!
        @techs_due&.delete(char)
        s = char.respond_to?(:session) ? char.session : nil
        return unless s && config("gmcp", true) && s.respond_to?(:gmcp) && @engine.shortcuts.enabled?
        return unless Session.wants_gmcp?(s, "Char.Techniques")

        s.gmcp("Char.Techniques", { "techniques" => @engine.shortcuts.payload(char) })
      end

      # Called by the combat system's protocol flush for a player with news.
      def flush_techniques(char)
        send_techniques(char) if @techs_due&.key?(char)
      end

      # -- diagnostics --------------------------------------------------------------------------------------

      DIAG_EVERY = 60.0
      def diag(char, defn, msg)
        key = [char.id, defn.id]
        @diag ||= {}
        return if (at = @diag[key]) && now - at < DIAG_EVERY

        @diag[key] = now
        @diag.shift while @diag.size > 2000
        Log.debug("autotech: #{char.name} #{defn.id}: #{msg}") if Log.respond_to?(:debug)
      end

      def forget(char)
        @last.delete_if { |(cid, _), _| cid == char.id }
        @failed.delete_if { |(cid, _), _| cid == char.id }
        @defended.delete(char.id)
      end

      # -- words for the status table -----------------------------------------------------------------------

      STATUS_WORDS = {
        ready: "Ready", disabled: "Disabled", gone: "Gone", restricted: "Not allowed", ultimate: "Needs ultimates on",
        unavailable: "Unavailable", cooldown: "CD", resting: "Failed: waiting", conditions: "Conditions not met",
        target: "No valid target", active: "Already active", resources: "Not enough resources", reserve: "Below reserve",
        invalid: "Can't now"
      }.freeze

      def status_word(st, extra = nil)
        case st
        when :cooldown then "CD: #{extra.to_f.ceil}s"
        when :unavailable then extra.to_s.include?("equip") || extra.to_s.include?("wield") ? "Missing equipment" : "Unavailable"
        when :invalid
          w = extra.to_s.downcase
          if w.include?("reach") || w.include?("range") || w.include?("too far") || w.include?("closer") then "Out of range"
          elsif w.include?("wield") || w.include?("weapon") || w.include?("equip") then "Missing equipment"
          else "Can't now"
          end
        else STATUS_WORDS[st] || st.to_s
        end
      end
    end
  end
end
