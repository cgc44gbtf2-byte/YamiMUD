# frozen_string_literal: true

module YamiMUD
  module Presentation
    # (1.0.12) Combat narration (docs/PRESENTATION.md#narration): one
    # sentence for an exchange the combat system has already resolved,
    # from the facts of its outcome: the attack, its damage type, how hard
    # it landed against the defender's health, the body part, a critical
    # hit, the defence that stopped it, and, in the cinematic mode, the
    # attacker's form, size and surroundings. Narration never decides
    # anything and never says more than the outcome holds: a miss is
    # never told as a hit, a parry never as a dodge.
    #
    # Builders add templates for an action, a weapon (an item prototype or
    # a weapon class), an attacking or attacked creature, a damage type,
    # or for every attack of a pack:
    #
    #   combat_narration :ashmaw_bite, when: { creature: "ad_catalog:ashmaw", contact: :hit },
    #                    text: ["%{attacker} clamp%{s} %{attackers} jaws on %{location}!"]
    #
    # or as combat_narration records in the Studio, or as an action's own
    # messages (messages: { hit: "...", crit: "...", miss: "..." }).
    #
    # Tokens: %{attacker} %{attackers} (the attacker as subject, and its
    # possessive: "you", "your" for the attacker's own reader), %{target}
    # %{targets} %{defender} (the one attacked), %{location} (target and
    # body part: "Ashmaw's flank"), %{part}, %{at} (" across the flank"),
    # %{weapon} (what the attack is called), %{item} (the weapon's name),
    # %{ability} (the action's name), %{verb} (a verb for the severity, for
    # the attacker as subject), %{verb3} (the same, for a noun subject),
    # %{damage} (the main damage type), %{shield}, %{form}, %{env}; and
    # agreement with "you": %{s} %{es} %{ies} %{is} %{has} after the
    # attacker's verbs, %{ds} %{des} %{dies} %{dis} after the defender's
    # ("%{attacker} slash%{es} %{target}" is "You slash Bo" and "Aria
    # slashes Bo").
    class Narration
      CONTACTS = %w[hit crit glancing partial dodged parried blocked missed activate].freeze
      WHEN_KEYS = %w[action weapon creature target damage contact min_severity].freeze
      TOKENS = %w[attacker attackers target targets defender location part at weapon item ability verb verb3 damage shield form env
                  s es ies is has ds des dies dis own].freeze
      TOKEN = /%\{([a-z0-9_]+)\}/

      # Severity, as a share of the defender's maximum health: tiers 0-5.
      TIERS = [0, 3, 8, 15, 25, 40].freeze

      # Verbs for a noun as subject ("Your slash cuts..."), tier by tier.
      LADDERS = {
        "slashing" => ["nick", "graze", "cut", "slash", "carve into", "cleave through"],
        "piercing" => ["prick", "graze", "pierce", "puncture", "drive deep into", "skewer"],
        "blunt" => ["tap", "clip", "strike", "batter", "smash", "crush"],
        "fire" => ["singe", "scorch", "burn", "sear", "engulf", "immolate"],
        "cold" => ["chill", "nip", "frost", "freeze", "rime", "encase"],
        "lightning" => ["prickle", "jolt", "shock", "arc through", "blast", "overload"],
        "energy" => ["flicker over", "graze", "burn into", "blast", "tear into", "rip through"],
        "poison" => ["sting", "sicken", "poison", "envenom", "flood", "ravage"],
        "acid" => ["spatter", "etch", "burn", "eat into", "dissolve into", "melt into"],
        "psychic" => ["brush", "unsettle", "assail", "rattle", "overwhelm", "shatter"],
        "spiritual" => ["brush", "unsettle", "smite", "sear", "scour", "rend"],
        "explosive" => ["pepper", "rock", "blast", "tear into", "rip into", "shred"]
      }.freeze
      # (the engine's words before 1.0.12, for types without a ladder)
      DEFAULT_LADDER = ["barely scratch", "graze", "hit", "wound", "badly wound", "devastate"].freeze
      # Types that strike the mind, not a body part.
      NO_PART = %w[psychic spiritual].freeze
      PREPOSITION = { "slashing" => "across", "piercing" => "in", "blunt" => "on" }.freeze

      # Attacks a person can be the subject of ("Kael slashes Ashmaw").
      NOUN_VERBS = {
        "slash" => "slash", "chop" => "chop", "hew" => "hew", "stab" => "stab", "thrust" => "stab", "bash" => "bash",
        "smash" => "smash", "strike" => "strike", "lash" => "lash", "punch" => "punch", "kick" => "kick", "claw" => "rake",
        "bite" => "bite", "sweep" => "sweep", "shot" => "shoot", "arrow" => "shoot", "bolt" => "shoot", "attack" => "strike"
      }.freeze
      ADVERBS = ["lightly ", "", "", "", "savagely ", "brutally "].freeze

      BUILTIN = {
        "hit" => {
          noun: ["%{attackers} %{weapon} %{verb3} %{location}."],
          person: ["%{attacker} %{verb} %{target}%{at}."]
        },
        "glancing" => { noun: ["%{attackers} %{weapon} glances off %{location}."] },
        "partial" => { noun: ["%{attackers} %{weapon} %{verb3} %{location} through the guard.",
                              "%{attackers} %{weapon} slips past the guard and %{verb3} %{location}."] },
        "dodged" => { noun: ["%{defender} dodge%{ds} %{attackers} %{weapon}.", "%{defender} twist%{ds} away from %{attackers} %{weapon}.",
                             "%{attackers} %{weapon} finds only air as %{defender} sidestep%{ds}."] },
        "parried" => { noun: ["%{defender} parr%{dies} %{attackers} %{weapon}.", "%{defender} turn%{ds} aside %{attackers} %{weapon}."] },
        "blocked" => { noun: ["%{defender} block%{ds} %{attackers} %{weapon}."],
                       shield: ["%{defender} catch%{des} %{attackers} %{weapon} on %{shield}."] },
        "missed" => { noun: ["%{attackers} %{weapon} misses %{target}.", "%{attackers} %{weapon} goes wide of %{target}."],
                      person: ["%{attacker} swing%{s} at %{target} and miss%{es}."] }
      }.freeze

      # One exchange, as narration needs it. view: whose sentence it is.
      Facts = Struct.new(:attacker, :attackers, :defender, :defenders, :part, :weapon, :item, :ability, :type, :tier, :contact,
                         :crit, :action, :weapon_key, :creature, :target_creature, :shield, :form, :env, :size_diff,
                         :basic, :melee, :seed, :att_you, :def_you, :mode, :category, :hits, :area, :kind, :own, keyword_init: true)

      # (1.0.12) An action's own messages may give a line a severity range:
      # { text:, min_severity:, max_severity: } (0 a scratch, 5 devastating).
      def self.check_own!(msgs, where = "messages")
        return msgs unless msgs.is_a?(Hash)

        msgs.each do |k, v|
          Array(v).each do |e|
            next unless e.is_a?(Hash)

            e = e.to_h { |a, b| [a.to_s, b] }
            bad = e.keys - %w[text min_severity max_severity]
            raise ValidationError, "#{where}.#{k}: unknown key #{bad.join(', ')} (text, min_severity, max_severity)" unless bad.empty?
            raise ValidationError, "#{where}.#{k}: each line needs a text" if e["text"].to_s.strip.empty?
            raise ValidationError, "#{where}.#{k}: a text is at most 300 characters" if e["text"].to_s.length > 300

            %w[min_severity max_severity].each do |s|
              next unless e.key?(s)
              raise ValidationError, "#{where}.#{k}: #{s} is 0 (a scratch) to 5 (devastating)" unless e[s].to_s.match?(/\A[0-5]\z/)
            end
            if e["min_severity"] && e["max_severity"] && e["min_severity"].to_i > e["max_severity"].to_i
              raise ValidationError, "#{where}.#{k}: min_severity is above max_severity"
            end
            unknown = e["text"].to_s.scan(TOKEN).flatten.uniq - TOKENS
            raise ValidationError, "#{where}.#{k}: unknown tokens #{unknown.join(', ')}" unless unknown.empty?
          end
        end
        msgs
      end

      def self.check!(spec, where = "combat_narration")
        raise ValidationError, "#{where}: a hash" unless spec.is_a?(Hash)

        w = spec["when"] || spec[:when] || {}
        raise ValidationError, "#{where}: when must be a hash" unless w.is_a?(Hash)

        w = w.to_h { |k, v| [k.to_s, v.is_a?(Array) ? v.map(&:to_s) : (v.is_a?(Symbol) ? v.to_s : v)] }
        bad = w.keys - WHEN_KEYS
        raise ValidationError, "#{where}: unknown condition #{bad.join(', ')} (conditions: #{WHEN_KEYS.join(', ')})" unless bad.empty?
        if w["contact"] && !(Array(w["contact"]) - CONTACTS).empty?
          raise ValidationError, "#{where}: contact is one of #{CONTACTS.join(', ')}"
        end
        if w.key?("min_severity") && !w["min_severity"].to_s.match?(/\A[0-5]\z/)
          raise ValidationError, "#{where}: min_severity is 0 (a scratch) to 5 (devastating)"
        end

        text = Array(spec["text"] || spec[:text]).map(&:to_s)
        raise ValidationError, "#{where}: at least one text" if text.empty? || text.any? { |t| t.strip.empty? }

        text.each do |t|
          raise ValidationError, "#{where}: a text is at most 300 characters" if t.length > 300
          raise ValidationError, "#{where}: texts can't contain links" if t.match?(/\{\/?send/i)

          unknown = t.scan(TOKEN).flatten.uniq - TOKENS
          raise ValidationError, "#{where}: unknown tokens #{unknown.join(', ')} (tokens: #{TOKENS.join(', ')})" unless unknown.empty?

          Messages.check!(t)
        end
        { "when" => w, "text" => text }
      end

      def self.tier(pct) = TIERS.rindex { |min| pct.to_f >= min } || 0

      # Every verb the built-in narration may give a noun ("cuts", "crushes",
      # "grazes"...), and its other outcomes: for tests and tools that look
      # for a blow being told.
      def self.blow_words
        @blow_words ||= begin
          verbs = (LADDERS.values.flatten + DEFAULT_LADDER).uniq.map { |v| third_person(v) }
          Regexp.union(*(verbs + ["misses", "goes wide", "glances off", "finds only air", "slips past"]).sort_by { |v| -v.length })
        end
      end

      # The ways a defence is told ("dodges", "twists away from"...).
      def self.avoid_words = /dodges|twists away from|sidesteps|parries|turns aside|blocks|catches/

      def self.third_person(verb)
        word, rest = verb.to_s.split(" ", 2)
        return "#{word} #{third_person(rest)}" if rest && word.end_with?("ly") # ("barely scratch" -> "barely scratches")

        w = if word.match?(/(s|sh|ch|x|z|o)\z/) then "#{word}es"
            elsif word.match?(/[^aeiou]y\z/) then "#{word[0..-2]}ies"
            else "#{word}s"
            end
        rest ? "#{w} #{rest}" : w
      end

      def initialize(presentation)
        @p = presentation
        @turns = {}
      end

      # The builders' templates: packs', then the Studio's (kept until
      # records or packs change).
      def templates
        sig = [@p.records.object_id, @p.engine.content.object_id]
        return @templates[1] if @templates && @templates[0] == sig

        list = []
        @p.engine.content.all(:combat_narration).each do |d|
          list << { "when" => d[:when] || {}, "text" => Array(d[:text]), "source" => "pack #{d.pack}", "id" => d.id.to_s }
        end
        @p.records.all("combat_narration").each do |r|
          list << Narration.check!(r.data, "combat_narration #{r.id}").merge("source" => "studio", "id" => r.id.to_s)
        rescue ValidationError => e
          Log.warn("presentation: #{e.message}")
        end
        @templates = [sig, list.freeze]
        list
      end

      def changed! = @templates = nil

      # The sentence for one reader's view of an exchange.
      def sentence(f, own: nil)
        contact = f.contact.to_s
        text = pick_template(f, contact, own) || builtin(f, contact)
        fill(text, f)
      end

      # An ability's activation line ("You unleash a sweeping arc..."):
      # its own, a builder's, or (1.0.12) one for what kind of action it
      # is: every technique has a build-up, never only its name.
      # (1.0.35) An action's own line for one of its stages.
      def line(text, f) = fill(text, f)

      def activation(f, own: nil)
        t = Array(own&.[]("activate")).first || best(f, "activate") || builtin_activation(f)
        t && fill(t, f)
      end

      BUILDUPS = {
        "flurry" => ["%{attacker} coil%{s} for a flurry of blows.", "%{attacker} settle%{s} into a rhythm, ready to strike again and again."],
        "area" => ["%{attacker} gather%{s} power that spreads to everyone close.", "The air around %{attacker} tightens as something wide begins."],
        "heavy_attack" => ["%{attacker} shift%{s} %{own} grip and wind%{s} up for %{ability}.", "%{attacker} plant%{s} %{own} feet, drawing back for %{ability}."],
        "unarmed_attack" => ["%{attackers} hands tense as %{attacker} set%{s} %{own} stance.", "%{attacker} sink%{s} low, gathering %{own} strength."],
        "ranged_attack" => ["%{attacker} take%{s} aim.", "%{attacker} line%{s} up the shot."],
        "special" => ["%{attacker} draw%{s} on %{own} power.", "Something gathers around %{attacker}."],
        "defend" => ["%{attacker} set%{s} %{own} guard.", "%{attacker} plant%{s} %{own} feet and brace%{s}."],
        "utility" => ["%{attacker} focus%{es} inward.", "%{attacker} take%{s} a slow, steady breath."]
      }.freeze

      def builtin_activation(f)
        key = if f.area then "area"
              elsif f.hits.to_i > 1 then "flurry"
              elsif BUILDUPS.key?(f.category.to_s) then f.category.to_s
              elsif f.kind.to_s == "defense" then "defend"
              elsif f.kind.to_s == "attack" then "special"
              else "utility"
              end
        list = BUILDUPS[key].compact
        list.empty? ? nil : vary(list, f, "buildup:#{key}")
      end

      private

      def pick_template(f, contact, own)
        if own
          keys = case contact
                 when "hit" then f.crit ? %w[crit hit impact] : %w[hit impact]
                 when "glancing", "partial" then %W[#{contact} hit impact]
                 when "dodged", "parried", "blocked" then %W[#{contact} avoid miss]
                 when "missed" then %w[miss]
                 else []
                 end
          keys.each do |k|
            list = own_texts(own[k], f)
            return vary(list, f, "own:#{k}") unless list.empty?
          end
        end
        best(f, f.crit && contact == "hit" ? "crit" : contact) || (f.crit && contact == "hit" ? best(f, "hit") : nil)
      end

      # (1.0.12) An ability's own lines for one outcome: plain texts, or
      # { text:, min_severity:, max_severity: } so a line that boasts of
      # a devastating blow is told only for one. Severity is 0 (a
      # scratch) to 5 (devastating), as the damage verbs climb.
      def own_texts(entry, f)
        tier = f.tier.to_i
        Array(entry).filter_map do |e|
          next e.to_s unless e.is_a?(Hash)

          lo = e["min_severity"] || e[:min_severity]
          hi = e["max_severity"] || e[:max_severity]
          next if lo && tier < lo.to_i
          next if hi && tier > hi.to_i

          (e["text"] || e[:text]).to_s
        end.reject(&:empty?)
      end

      def best(f, contact)
        top = 0
        pool = []
        templates.each do |t|
          w = t["when"]
          next unless w["contact"].nil? ? %w[hit glancing partial crit].include?(contact) : Array(w["contact"]).map(&:to_s).include?(contact)
          next if w["min_severity"] && f.tier.to_i < w["min_severity"].to_i

          score = 1
          { "action" => [f.action, 32], "weapon" => [f.weapon_key, 16], "creature" => [f.creature, 8],
            "target" => [f.target_creature, 4], "damage" => [f.type, 2] }.each do |k, (have, pts)|
            next unless w.key?(k)

            score = nil if (Array(w[k]).map(&:to_s) & Array(have).map(&:to_s)).empty? # (a condition may list several)
            break if score.nil?

            score += pts
          end
          next unless score

          if score > top
            top = score
            pool = t["text"].dup
          elsif score == top
            pool.concat(t["text"])
          end
        end
        pool.empty? ? nil : vary(pool, f, "b:#{contact}:#{top}")
      end

      def builtin(f, contact)
        set = BUILTIN[contact] || BUILTIN["missed"]
        pool = []
        case contact
        when "hit"
          pool.concat(set[:noun])
          pool.concat(set[:person]) if person_verb(f)
        when "blocked"
          pool.concat(f.shield ? set[:shield] : set[:noun])
        when "missed"
          pool.concat(set[:noun])
          pool.concat(set[:person]) if f.melee && f.basic
        else
          pool.concat(set[:noun])
        end
        vary(pool, f, "builtin:#{contact}")
      end

      # Some variety, without chance: each attacker goes round its
      # choices (the combat system's own randomness is never touched).
      def vary(list, f, key)
        return list.first if list.size == 1

        k = "#{f.seed.to_i & 0xffff}:#{f.attackers}:#{key}"
        @turns.clear if @turns.size > 2000
        n = @turns[k] = (@turns[k] || (f.seed.to_i % list.size)) + 1
        list[n % list.size]
      end

      def person_verb(f) = f.basic && !f.ability && NOUN_VERBS[f.weapon.to_s.downcase]

      # (1.0.12) A verb that would echo its noun ("Your slash slashes",
      # "the blast blasts") gives way to another of the same weight.
      ECHO_ALTERNATIVES = {
        "slash" => "rake", "cut" => "open", "strike" => "hit", "batter" => "pound", "smash" => "crash into", "crush" => "pulverize",
        "blast" => "hammer", "burn" => "scorch", "shock" => "jolt", "pierce" => "punch through", "sear" => "char", "freeze" => "rime",
        "graze" => "scrape", "nick" => "scratch", "tap" => "knock", "clip" => "catch", "stab" => "punch into", "shoot" => "hit"
      }.freeze

      def unechoed(verb, noun, ladder, tier)
        head = verb.to_s.split.first.to_s
        word = noun.to_s.downcase.split.last.to_s
        return verb unless !head.empty? && !word.empty? && (word.start_with?(head[0, 4]) || head.start_with?(word[0, 4]))

        alt = ECHO_ALTERNATIVES[head]
        return verb.sub(head, alt) if alt

        [ladder[tier + 1], ladder[tier - 1]].compact.find { |v| !v.split.first.to_s.start_with?(word[0, 4]) } || verb
      end

      def ladder(f) = LADDERS[f.type.to_s] || DEFAULT_LADDER

      def tier_of(f) = (f.tier.to_i + (f.crit ? 1 : 0)).clamp(0, 5)

      def fill(text, f)
        mind = NO_PART.include?(f.type.to_s)
        part = mind ? nil : f.part
        targets = f.def_you ? "your" : f.defenders
        location = part ? "#{targets} #{part}" : (f.def_you ? "you" : f.defender)
        at = part ? " #{PREPOSITION[f.type.to_s] || 'on'} the #{part}" : ""
        t = tier_of(f)
        base = unechoed(ladder(f)[t], f.weapon, ladder(f), t)
        pv = person_verb(f)
        verb = pv ? "#{ADVERBS[t]}#{f.att_you ? pv : third(pv)}" : (f.att_you ? base : third(base))
        vars = {
          "attacker" => f.att_you ? "you" : f.attacker, "attackers" => f.att_you ? "your" : f.attackers,
          "target" => f.def_you ? "you" : f.defender, "defender" => f.def_you ? "you" : f.defender, "targets" => targets,
          "location" => location, "part" => part.to_s, "at" => at, "weapon" => f.weapon.to_s, "item" => f.item.to_s,
          "ability" => f.ability.to_s, "verb" => verb, "verb3" => third(base), "damage" => f.type.to_s.tr("_", " "),
          "shield" => f.shield ? "#{targets} #{f.shield}" : "#{targets} shield", "form" => f.form.to_s, "env" => f.env.to_s,
          "own" => f.att_you ? "your" : (f.own || "their"),
          "s" => f.att_you ? "" : "s", "es" => f.att_you ? "" : "es", "ies" => f.att_you ? "y" : "ies",
          "is" => f.att_you ? "are" : "is", "has" => f.att_you ? "have" : "has",
          "ds" => f.def_you ? "" : "s", "des" => f.def_you ? "" : "es", "dies" => f.def_you ? "y" : "ies", "dis" => f.def_you ? "are" : "is"
        }
        out = text.gsub(TOKEN) { vars[Regexp.last_match(1)].to_s }
        out = cinematic(out, f) if f.mode == "cinematic"
        upfirst(out)
      end

      # The cinematic mode's setting: the attacker's form and size before
      # a sentence, the surroundings after it (only what is true now).
      def cinematic(s, f)
        lead = if f.form && !f.form.to_s.empty? then "#{f.form}, "
               elsif f.size_diff.to_i >= 2 then "Towering over #{f.def_you ? 'you' : f.defender}, "
               end
        s = "#{lead}#{s[0].downcase}#{s[1..]}" if lead && f.contact.to_s == "hit" && s.match?(/\A(you|#{Regexp.escape(f.attacker.to_s)}) /i)
        s = s.sub(/([.!])\z/) { " #{f.env}#{Regexp.last_match(1)}" } if f.env && !f.env.to_s.empty?
        s
      end

      # "carve into" -> "carves into", "parry" -> "parries", "lay open" -> "lays open".
      def third(verb) = Narration.third_person(verb)

      # The first letter up, after any colour tags or person references.
      def upfirst(s) = s.sub(/\A((?:\{[^}]*\})*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }
    end
  end
end
