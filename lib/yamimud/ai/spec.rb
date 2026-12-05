# frozen_string_literal: true

module YamiMUD
  # Autonomous NPCs: a utility-based decision system for NPCs whose
  # prototype has a "mind". Simple NPCs keep their lightweight routines
  # (RoutineRunner) and cost nothing here.
  #
  # Nothing in this module is a character statistic: needs and personality
  # traits are numbers the decision system uses to choose what an NPC does
  # next, and content packs may define their own.
  module AI
    BUILTIN_TRAITS = %w[sociability diligence curiosity courage greed caution].freeze
    BUILTIN_ACTIVITIES = %w[sleep eat work travel trade socialize investigate gather flee wander].freeze

    # Built-in needs: 100 = satisfied. decay: points lost per game hour.
    BUILTIN_NEEDS = {
      "energy" => { "decay" => 4.0, "start" => 80 },
      "hunger" => { "decay" => 6.0, "start" => 80 },  # 100 = fed
      "social" => { "decay" => 3.0, "start" => 70 },
      "purpose" => { "decay" => 5.0, "start" => 60 },
      "curiosity" => { "decay" => 2.0, "start" => 70 },
      "safety" => { "decay" => -20.0, "start" => 100 } # recovers by itself when no danger is perceived
    }.freeze

    # Validates prototype "mind" data (builder input or DSL).
    #
    #   {"personality": "<id>", "traits": {"curiosity": 0.8},
    #    "occupation": "<id or word>", "home": "area:room", "work": "area:room",
    #    "market": "area:room", "work_hours": "8-18", "wage": 5,
    #    "needs": {"hunger": {"decay": 8}}, "activities": ["sleep", "work", ...],
    #    "schedule": [{"at": "22-6", "activity": "sleep"}],
    #    "food": ["area:bread"], "gather": ["area:ore_vein"], "sells": ["area:ore"],
    #    "detail": "auto|full|low", "memory": 20}
    module Spec
      KEYS = %w[personality traits occupation home work market work_hours wage needs activities schedule
                food gather sells detail memory notes].freeze

      module_function

      def check(value)
        raise ValidationError, "mind must be a JSON object" unless value.is_a?(Hash)

        bad = value.keys.map(&:to_s) - KEYS
        raise ValidationError, "mind has no field #{bad.first} (fields: #{KEYS.join(', ')})" unless bad.empty?

        out = {}
        value.each do |k, v|
          k = k.to_s
          out[k] = case k
                   when "personality", "occupation" then id!(k, v)
                   when "home", "work", "market" then ref!(k, v)
                   when "traits" then traits!(v)
                   when "work_hours" then hours!(v)
                   when "wage" then int!(k, v, 0, 1_000_000)
                   when "memory" then int!(k, v, 0, 200)
                   when "needs" then needs!(v)
                   when "activities" then list!(k, v) { |a| id!(k, a) }
                   when "schedule" then schedule!(v)
                   when "food", "gather", "sells" then list!(k, v) { |r| ref!(k, r) }
                   when "detail"
                     raise ValidationError, "detail is auto, full or low" unless %w[auto full low].include?(v.to_s)

                     v.to_s
                   when "notes" then v.to_s[0, 500]
                   end
        end
        out
      end

      def id!(k, v)
        s = v.to_s.downcase
        raise ValidationError, "#{k}: '#{v}' is not an identifier" unless Attributes::ID.match?(s)

        s
      end

      def ref!(k, v)
        s = v.to_s.downcase
        raise ValidationError, "#{k}: '#{v}' is not an id like area:key" unless ID.ref?(s)

        s
      end

      def int!(k, v, min, max)
        i = Integer(v.to_s, exception: false)
        raise ValidationError, "#{k} is a whole number #{min}-#{max}" unless i&.between?(min, max)

        i
      end

      def hours!(v)
        s = v.to_s
        raise ValidationError, "hours are a range like 8-18" unless s.match?(/\A\d{1,2}-\d{1,2}\z/)

        s
      end

      def traits!(v)
        raise ValidationError, "traits map names to 0..1" unless v.is_a?(Hash)

        v.to_h do |name, x|
          f = Float(x.to_s, exception: false)
          raise ValidationError, "trait #{name} must be between 0 and 1" unless f&.between?(0, 1)

          [id!("traits", name), f]
        end
      end

      def needs!(v)
        raise ValidationError, "needs map names to {decay, start}" unless v.is_a?(Hash)

        v.to_h do |name, spec|
          raise ValidationError, "need #{name}: an object like {\"decay\": 5}" unless spec.is_a?(Hash)

          clean = {}
          spec.each do |sk, sv|
            raise ValidationError, "need #{name}: fields are decay and start" unless %w[decay start].include?(sk.to_s)

            f = Float(sv.to_s, exception: false) or raise ValidationError, "need #{name}: #{sk} must be a number"
            clean[sk.to_s] = sk.to_s == "start" ? f.clamp(0, 100) : f.clamp(-1000, 1000)
          end
          [id!("needs", name), clean]
        end
      end

      def list!(k, v)
        list = v.is_a?(Array) ? v : v.to_s.split(/[\s,]+/)
        raise ValidationError, "#{k}: at most 32 entries" if list.size > 32

        list.reject { |x| x.to_s.empty? }.map { |x| yield x }.uniq
      end

      def schedule!(v)
        raise ValidationError, "schedule is a list of {\"at\": \"22-6\", \"activity\": \"sleep\"}" unless v.is_a?(Array)
        raise ValidationError, "schedule: at most 24 entries" if v.size > 24

        v.map do |e|
          raise ValidationError, "schedule entries are objects" unless e.is_a?(Hash)

          { "at" => hours!(e["at"]), "activity" => id!("schedule", e["activity"]),
            "weight" => (Float(e["weight"].to_s, exception: false) || 1.0).clamp(0, 10) }
        end
      end
    end
  end
end
