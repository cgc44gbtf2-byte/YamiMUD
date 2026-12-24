# frozen_string_literal: true

module YamiMUD
  module Combat
    class AutoTech
      # A restricted, declarative condition language: words are parsed into
      # a small tree (never evaluated as code) and checked against what the
      # combat system says.
      #
      #   self.hp < 40%           self.stamina >= 30      target.hp <= 25%
      #   companion.hp < 50%      party.hp < 60%          enemies >= 3
      #   self has <state>        self lacks <state>      target has <state>
      #   after block | after dodge | after parry | after defense   (within 3 s)
      #   weapon <class or category or word of its name>
      #   transformed | not transformed
      #   target.distance <= 0    (rooms away)            target in melee | target at range
      #   outnumbered             always
      #
      # joined with 'and' and 'or' ('and' binds first): "self.hp < 40% and
      # enemies >= 2 or self.hp < 20%". At most `combat.autotech.max_conditions`
      # (6) parts, 200 characters.
      class Rules
        OPS = %w[<= >= != < > =].freeze
        SUBJECTS = %w[self target companion party].freeze
        RES_WORDS = { "hp" => "health", "health" => "health", "sta" => "stamina", "stam" => "stamina", "eng" => "energy",
                      "en" => "energy", "mp" => "mana" }.freeze
        DEFENSES = %w[block dodge parry defense].freeze

        def initialize(at)
          @at = at
          @cache = {}
        end

        def engine = @at.engine
        def resources = (engine.rpg.respond_to?(:resources?) && engine.rpg.resources? ? engine.rpg.defs.resources.keys.map(&:to_s) : [])

        # The tree for some words, or raises ValidationError saying what is wrong.
        def parse(text)
          src = text.to_s.strip.downcase
          raise ValidationError, "A condition is needed (as 'self.hp < 40%')." if src.empty?
          raise ValidationError, "That condition is too long (200 characters at most)." if src.size > 200
          return @cache[src] if @cache.key?(src)

          groups = src.split(/\s+or\s+/).map { |g| g.split(/\s+and\s+/).map { |a| atom(a.strip) } }
          n = groups.flatten.size
          max = @at.config("max_conditions", 6).to_i
          raise ValidationError, "That condition has #{n} parts; #{max} at most." if n > max

          @cache.shift while @cache.size > 500
          @cache[src] = groups.freeze
        end

        # A state by its id or its name ("self lacks guarded"): a misspelt
        # one would never be true, so it is refused when set.
        def state_known?(w)
          defs = @at.combat.defs
          defs.all(:state).any? { |sid, d| sid.to_s == w || d.name.to_s.downcase.tr(" ", "_") == w }
        rescue StandardError
          true
        end

        def atom(s)
          case s
          when "always", "true", "in combat", "fighting" then { "t" => "always" }
          when "outnumbered" then { "t" => "outnumbered" }
          when "transformed" then { "t" => "transformed", "v" => true }
          when "not transformed" then { "t" => "transformed", "v" => false }
          when /\Aafter (#{DEFENSES.join('|')})\z/ then { "t" => "defended", "k" => Regexp.last_match(1) }
          when /\A(?:weapon|wielding) ([a-z0-9_ ]{2,30})\z/ then { "t" => "weapon", "w" => Regexp.last_match(1).strip }
          when "target in melee" then { "t" => "melee", "v" => true }
          when "target at range" then { "t" => "melee", "v" => false }
          when /\A(self|target|companion) (has|lacks) ([a-z0-9_ ]{2,40})\z/
            w = Regexp.last_match(3).strip.tr(" ", "_")
            node = { "t" => "state", "s" => Regexp.last_match(1), "has" => Regexp.last_match(2) == "has", "w" => w }
            raise ValidationError, "There is no state called '#{w.tr('_', ' ')}'." unless state_known?(w)

            node
          when /\Aenemies\s*(#{OPS.map { |o| Regexp.escape(o) }.join('|')})\s*(\d{1,2})\z/
            { "t" => "enemies", "op" => Regexp.last_match(1), "n" => Regexp.last_match(2).to_i }
          when /\Atarget\.distance\s*(#{OPS.map { |o| Regexp.escape(o) }.join('|')})\s*(\d{1,2})\z/
            { "t" => "distance", "op" => Regexp.last_match(1), "n" => Regexp.last_match(2).to_i }
          when /\A(self|target|companion|party)\.(?:lowest_)?([a-z_]{2,20})\s*(#{OPS.map { |o| Regexp.escape(o) }.join('|')})\s*(\d{1,6})\s*(%?)\z/
            subj, res, op, n, pc = Regexp.last_match.captures
            r = RES_WORDS[res] || res
            unless resources.include?(r)
              raise ValidationError, "'#{res}' isn't a resource here (#{(RES_WORDS.keys + resources).uniq.first(10).join(', ')})."
            end
            raise ValidationError, "A percentage is 0 to 100." if pc == "%" && n.to_i > 100

            { "t" => "res", "s" => subj, "r" => r, "op" => op, "n" => n.to_i, "pct" => pc == "%" }
          else
            raise ValidationError, "I don't understand '#{s}'. Conditions: self.hp < 40%, target.hp <= 25%, enemies >= 3, " \
                                   "self has <state>, after block, weapon <kind>, transformed, target in melee, outnumbered, always ('help autotech')."
          end
        end

        def holds?(text, char, current)
          tree = begin
            parse(text)
          rescue ValidationError
            return false # (a condition that no longer reads, a resource gone: never true)
          end
          tree.any? { |group| group.all? { |a| check(a, char, current) } }
        end

        def cmp(a, op, b)
          case op
          when "<" then a < b
          when "<=" then a <= b
          when ">" then a > b
          when ">=" then a >= b
          when "=" then a == b
          when "!=" then a != b
          end
        end

        def check(a, char, current)
          c = @at.combat
          case a["t"]
          when "always" then true
          when "outnumbered" then @at.enemies(char).size > @at.allies_here(char).size + 1
          when "transformed" then !c.transformation_phrase(char).nil? == a["v"]
          when "defended" then @at.defended_recently?(char, a["k"])
          when "weapon"
            c.wielded_weapons(char).any? do |i|
              v = engine.gear.view(i)
              w = v.weapon || {}
              [w["class"], *Array(v.categories), *i.name.to_s.downcase.split].map(&:to_s).include?(a["w"]) || i.name.to_s.downcase.include?(a["w"])
            end
          when "melee"
            return false unless current

            idx = c.band_between(char, current)
            bands = c.defs.respond_to?(:bands) ? c.defs.bands : []
            melee = idx && bands[idx.to_i] && bands[idx.to_i]["melee"]
            dist = c.distance_rooms(char, current)
            return false if dist.nil? # (1.0.18) unreachable: neither in melee nor at range

            melee = dist.zero? && idx.to_i.zero? if melee.nil?
            melee == a["v"]
          when "enemies" then cmp(@at.enemies(char).size, a["op"], a["n"])
          when "distance"
            return false unless current

            dist = c.distance_rooms(char, current)
            !dist.nil? && cmp(dist, a["op"], a["n"])
          when "state"
            e = subject(a["s"], char, current) or return false
            has = c.states(e).any? do |sid, _|
              d = c.defs.state(sid)
              [sid.to_s, d&.name.to_s.downcase.tr(' ', '_')].include?(a["w"])
            end
            has == a["has"]
          when "res"
            ents = a["s"] == "party" ? @at.allies_here(char) + [char] : [subject(a["s"], char, current)].compact
            return false if ents.empty?

            vals = ents.map do |e|
              a["pct"] ? @at.pct(e, a["r"]) : engine.rpg.resource_value(e, a["r"]).to_f
            end
            cmp(vals.min, a["op"], a["n"].to_f)
          else false
          end
        rescue StandardError
          false
        end

        def subject(s, char, current)
          case s
          when "self" then char
          when "target" then current
          when "companion" then @at.companions_here(char).first
          end
        end

        # Words for a stored condition ("HP < 40%").
        def describe(text)
          return "Always" if text.nil?

          text.to_s.gsub(/self\.(hp|health)/i, "HP").gsub(/self\./i, "").gsub(/\s+/, " ")
        end
      end
    end
  end
end
