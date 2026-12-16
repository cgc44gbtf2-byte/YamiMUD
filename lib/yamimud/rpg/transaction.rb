# frozen_string_literal: true

module YamiMUD
  module RPG
    # The operations of one Library#transaction. Each is checked when called
    # and applied to the entity's StatBlock at once; if any raises, the
    # library puts the block back as it was.
    class Transaction
      include ResourceOps

      attr_reader :block
      attr_accessor :result, :fresh

      NONE_H = {}.freeze
      NONE_A = [].freeze
      # Collections made only when needed (most transactions touch one thing).
      def touched = @touched || NONE_H
      def rtouched = @rtouched || NONE_H
      def new_expiries = @new_expiries || NONE_A

      # track: keep values before each change (for change events);
      # notes: describe each change (for the audit log).
      def initialize(lib, block, track: true, notes: true)
        @lib = lib
        @block = block
        @track = track
        @notes = notes
        @touched = nil # stat id => [natural, effective, natural rank, effective rank] before
        @rtouched = nil # resource id => value before
        @new_expiries = nil
        @ops = nil
        @result = nil
      end

      def defs = @lib.defs
      def entity = @block.entity

      def set_base(stat, value)
        id = @lib.stat_id(stat)
        s = defs.stat(id)
        v = RPG.number(value, "#{s.name} base")
        raise ValidationError, "#{s.name} base must be within #{num(s.min)}..#{num(s.max)}" unless v.between?(s.min, s.max)

        @block.flag_stats! unless @block.stats_given?
        touch(id)
        @block.omit!(id, false) if @block.omitted.include?(id)
        @block.set_base!(id, v)
        note { "#{id} base=#{num(v)}" }
      end

      # NPCs only: back to the prototype's default.
      def clear_base(stat)
        id = @lib.stat_id(stat)
        touch(id)
        @block.clear_base!(id)
        note { "#{id} base=default" }
      end

      # Permanent progression. The packs' progression hooks see the amount
      # first and may change it (return a number) or refuse it (return false).
      def progress(stat, amount, via: :training)
        id = @lib.stat_id(stat)
        have!(id)
        case @lib.progression_policy(entity)
        when "none" then raise ValidationError, "#{entity.name}'s #{defs.stat(id).name} does not change"
        when "upgrades"
          raise ValidationError, "#{entity.name}'s #{defs.stat(id).name} improves through upgrades, not training" unless via.to_s == "upgrade"
        end
        amount = RPG.number(amount, "progression")
        @lib.progression_hooks.each do |hook|
          r = @lib.guarded("progression") { hook.call(entity, id, amount, @lib.api) }
          raise ValidationError, "#{defs.stat(id).name} cannot progress now" if r == false

          amount = RPG.number(r, "progression") if r.is_a?(Numeric)
        end
        set_progression(id, @block.progression(id) + amount)
        @result = amount
      end

      def set_progression(stat, value)
        id = @lib.stat_id(stat)
        have!(id)
        v = RPG.number(value, "progression")
        touch(id)
        @block.set_progression!(id, v)
        note { "#{id} progression=#{num(v)}" }
      end

      def apply(spec)
        mod = Modifier.build(spec, defs, now: @lib.now, lineage: @lib.lineage)
        mod.target == "stat" ? have!(mod.stat) : res_have!(mod.stat)
        pol = Calculator.policy_of(mod, defs)
        if pol.mode == "unique"
          key = Calculator.group_key(mod, defs, pol)
          other = @block.modifiers(mod.stat).find { |m| m.id != mod.id && Calculator.group_key(m, defs) == key }
          raise ValidationError, "#{defs.stat(mod.stat).name} already has #{other.id} (stacking: #{pol.id})" if other
        end
        limit = @lib.max_modifiers || 256
        if !@block.modifier(mod.id) && @block.modifier_count >= limit
          raise ValidationError, "an entity can have at most #{limit} modifiers"
        end

        touch_mod(mod)
        old = @block.modifier(mod.id)
        touch_mod(old) if old
        @block.put_mod!(mod)
        (@new_expiries ||= []) << [mod.expires_at, mod.id] if mod.expires_at
        note { "+#{mod.id} #{mod.op} #{num(mod.value)}" }
        @result = mod
      end

      def remove(mod_id)
        m = @block.modifier(mod_id) or raise ValidationError, "no modifier #{mod_id}"
        touch_mod(m)
        @block.delete_mod!(m.id)
        note { "-#{m.id}" }
        @result = m
      end

      # Removes every modifier matching all the given attributes
      # (e.g. source: "item:n-12" when an item is taken off).
      def remove_where(source: nil, category: nil, stat: nil, definition: nil)
        stat = stat && (defs.stat(stat) || defs.resource(stat) ? stat.to_s : @lib.stat_id(stat))
        list = @block.modifiers.select do |m|
          (source.nil? || m.source == source.to_s) && (category.nil? || m.category == category.to_s) &&
            (stat.nil? || m.stat == stat) && (definition.nil? || m.definition == definition.to_s)
        end
        list.each { |m| remove(m.id) }
        @result = list.size
      end

      # what: :progression, :modifiers, :base, :all (for one statistic or all).
      def reset(what = :all, stat: nil)
        what = what.to_s
        raise ValidationError, "reset what? progression, modifiers, base or all" unless %w[progression modifiers base all].include?(what)

        ids = stat ? [@lib.stat_id(stat)] : @block.ids
        ids.each do |id|
          set_progression(id, 0) if %w[progression all].include?(what) && !@block.progression(id).zero?
          @block.modifiers.select { |m| m.stat == id && m.target == "stat" }.each { |m| remove(m.id) } if %w[modifiers all].include?(what)
          next unless %w[base all].include?(what)

          if entity.is_a?(Character)
            set_base(id, @lib.starting_values(entity)[id] || defs.stat(id).start)
          elsif @block.base_overridden?(id)
            clear_base(id)
          end
        end
        @result = ids.size
      end

      # Gives or takes away one statistic for this entity.
      def omit(stat, omitted = true)
        id = @lib.stat_id(stat)
        touch(id)
        @block.omit!(id, omitted)
        note { "#{omitted ? 'omit' : 'restore'} #{id}" }
      end

      def validate!
        touched.each_key do |id|
          v = @block.effective(id)
          raise ValidationError, "#{id} is not a valid number" if v && !v.to_f.finite?
        end
        validate_resources!
      end

      # Statistics given explicitly (an NPC without prototype statistics).
      def mark_statistics
        @block.flag_stats!
      end

      def summary = (@ops || NONE_A).join("; ")[0, 400]

      # (1.0.0) A skill whose access or learned state changed: noted, so the
      # transaction saves the entity and announces it like any change.
      def skill_touch(id) = touch(id)

      private

      def have!(id)
        # A statistic change gives an NPC without statistics its statistics.
        @block.flag_stats! unless @block.stats_given?
        raise ValidationError, "#{entity.name} has no #{defs.stat(id).name}" unless @block.has?(id)
      end

      def touch_mod(m)
        m.target == "stat" ? touch(m.stat) : rtouch(m.stat)
      end

      # Notes a statistic as changed, with its values before (only when
      # someone listens for change events: otherwise they are not needed).
      def touch(id)
        return if @touched&.key?(id)

        # A pack's capacity or regeneration rule may read statistics:
        # resources are brought up to date before a statistic changes.
        @block.resource_ids.each { |r| rtouch(r) } if @lib.stat_linked_resources?

        (@touched ||= {})[id] = @track ? [@block.natural(id), @block.effective(id), @block.rank(id, :natural)&.name,
                                 @block.rank(id, :effective)&.name] : nil
      end

      def note = ((@ops ||= []) << yield if @notes)
      public :note

      def num(v) = v.to_f == v.to_i ? v.to_i.to_s : v.round(3).to_s
    end
  end
end
