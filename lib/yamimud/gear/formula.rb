# frozen_string_literal: true

module YamiMUD
  module Gear
    # Formulas as data, for advancement costs, chances, material quantities,
    # attribute scaling and resonance points (docs/ADVANCEMENT.md). Every
    # formula reads one variable, `x` (by default the level being reached;
    # "of" picks another: tier, tier_level, current, quality, rarity, points):
    #
    #   12                                                 constant
    #   {"type": "linear", "base": 10, "per": 5}           base + per × x
    #   {"type": "exponential", "base": 10, "factor": 1.5} base × factor^(x − 1)
    #   {"type": "stepped", "base": 10, "add": 20, "every": 3}
    #                                                      base + add × floor((x − 1) / every)
    #   {"type": "table", "values": [5, 8, 13, 21]}        values[x − 1] (the last beyond the table)
    #   {"type": "custom", "rule": "smith_cost"}           a pack's advancement_formula(:smith_cost) block
    #
    # Any formula may also have "min", "max" (clamped) and "round" (true:
    # a whole number). Custom rules are Ruby written by content packs (the
    # trusted interface every hook uses); builders' records can name one
    # but never contain code.
    module Formula
      TYPES = %w[linear exponential stepped table custom].freeze
      VARS = %w[level tier tier_level current quality rarity points].freeze
      KEYS = %w[type base per factor add every values rule of min max round].freeze

      module_function

      def check!(f, what)
        case f
        when Numeric then Gear.number(f, what)
        when String then Gear.number(f, what)
        when Hash
          bad = f.keys - KEYS
          raise ValidationError, "#{what}: unknown fields #{bad.join(', ')}" unless bad.empty?

          t = f["type"].to_s
          raise ValidationError, "#{what}.type must be one of #{TYPES.join(', ')}" unless TYPES.include?(t)
          raise ValidationError, "#{what}.of must be one of #{VARS.join(', ')}" if f["of"] && !VARS.include?(f["of"].to_s)

          %w[base per factor add min max].each { |k| Gear.number(f[k], "#{what}.#{k}") if f.key?(k) }
          case t
          when "exponential"
            fac = Gear.number(f["factor"] || 1, "#{what}.factor")
            raise ValidationError, "#{what}.factor must be between 0 and 100" unless fac.between?(0, 100)
          when "stepped"
            e = Gear.number(f["every"] || 1, "#{what}.every")
            raise ValidationError, "#{what}.every must be at least 1" if e < 1
          when "table"
            vals = f["values"]
            raise ValidationError, "#{what}.values must be a non-empty list of numbers" unless vals.is_a?(Array) && !vals.empty?
            raise ValidationError, "#{what}.values: at most 1000" if vals.size > 1000

            vals.each_with_index { |v, i| Gear.number(v, "#{what}.values[#{i}]") }
          when "custom"
            Gear.id!(f["rule"], "#{what}.rule")
          end
        else raise ValidationError, "#{what} must be a number or a formula ({\"type\": \"linear\", ...})"
        end
        f
      end

      # The value at `vars` ({"level" => 3, ...}). `rules` are the packs'
      # advancement_formula blocks; `ctx` is passed to them.
      def eval(f, vars, rules: {}, ctx: nil)
        case f
        when nil then 0.0
        when Numeric then f.to_f
        when String then f.to_f
        when Hash
          x = (vars[(f["of"] || "level").to_s] || 0).to_f
          v = case f["type"].to_s
              when "linear" then f["base"].to_f + f.fetch("per", 0).to_f * x
              when "exponential" then f.fetch("base", 1).to_f * (f.fetch("factor", 1).to_f**[x - 1, 0].max)
              when "stepped" then f["base"].to_f + f.fetch("add", 0).to_f * ((x - 1).clamp(0, Float::INFINITY) / f.fetch("every", 1).to_f).floor
              when "table"
                vals = f["values"]
                vals[(x.to_i - 1).clamp(0, vals.size - 1)].to_f
              when "custom"
                blk = rules[f["rule"].to_s] or raise ValidationError, "no advancement_formula #{f['rule']} (a content pack defines it)"
                begin
                  Float(blk.call(vars.transform_keys(&:to_sym), ctx || {}))
                rescue ValidationError
                  raise
                rescue StandardError => e # (a pack's bug is the pack's, reported as a bad value)
                  raise ValidationError, "advancement_formula #{f['rule']} failed: #{e.class}: #{e.message}"
                end
              else 0.0
              end
          v = [v, f["min"].to_f].max if f.key?("min")
          v = [v, f["max"].to_f].min if f.key?("max")
          v = v.round if f["round"]
          raise ValidationError, "formula gave #{v.inspect}" unless v.finite?

          v.to_f
        else 0.0
        end
      end
    end
  end
end
