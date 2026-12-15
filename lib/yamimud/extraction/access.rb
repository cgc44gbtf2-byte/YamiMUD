# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Who may take from a deposit, and what it costs (mixed into
    # Extraction::System). Docs: docs/EXTRACTION.md#ownership-and-access.
    #
    # Checked in this order, and none of them is skipped for an owner:
    #   1. the world: the room's no_extraction flag or restriction, an
    #      "extraction": false rule (zone or area);
    #   2. the deposit's access spec (public by default):
    #        public       false: only owners and what else the spec names
    #        owners       character names (with the deposit's owner, if a character)
    #        characters, accounts, flags, props, standing, role
    #        license      carrying that prototype, or having that flag
    #        rules        each named extraction_access_rule says yes (claims, territory, war)
    #        any          one of several specs
    #   3. a pack's :before_extract handler may still refuse (cancel).
    # Staff (the policy's staff_role) pass 2, never 1.
    module Access
      def role_of(c)
        return nil unless c.is_a?(Character)

        c.respond_to?(:session) && c.session.respond_to?(:account) && c.session.account&.role ||
          YamiMUD.best_effort("extraction: role") { @engine.accounts.find(c.account_name)&.role } || "player"
      end

      def staff?(c) = c.is_a?(Character) && Permissions.rank(role_of(c)) >= Permissions.rank(policy("staff_role"))

      # Why the world itself forbids extraction here (nil: it doesn't).
      def world_refusal(room)
        return "There is nothing to work here." unless room
        return "Extraction isn't allowed here." if world.restricted?(room, "no_extraction")
        return "Extraction isn't allowed here." if world.rules(room)["extraction"] == false

        nil
      end

      def owner_character_id(dep)
        o = dep["owner"].to_s
        o.start_with?("c:") ? o.delete_prefix("c:") : nil
      end

      def owner_of?(c, dep)
        id = owner_character_id(dep)
        (id && (c.id == id || c.name.casecmp?(id))) || Array(dep.dig_access("owners")).any? { |n| n.to_s.casecmp?(c.name) }
      end

      # [ok, why]
      def access_ok(c, dep)
        spec = dep["access"] || {}
        return [true, nil] if spec.empty? || staff?(c)
        return [true, nil] if owner_of?(c, dep)

        ok, why = meets(c, dep, spec)
        return [ok, why] unless ok
        return [false, why || "#{dep.name.sub(/\A./, &:upcase)} isn't yours to work."] if spec["public"] == false && !restricted_spec?(spec)

        [true, nil]
      end

      def restricted_spec?(spec) = (spec.keys - %w[public owners]).any?

      def meets(c, dep, spec)
        spec.each do |k, v|
          ok = case k.to_s
               when "public", "owners" then true
               when "characters" then Array(v).any? { |n| n.to_s.casecmp?(c.name) }
               when "accounts" then Array(v).any? { |n| n.to_s.casecmp?(c.account_name.to_s) }
               when "flags" then Array(v).any? { |f| c.flag?(f.to_s) }
               when "props" then v.all? { |pk, pv| Array(pv).map(&:to_s).include?(c[pk.to_s].to_s) }
               when "standing" then v.all? { |fac, min| c.respond_to?(:standing) && c.standing(fac.to_s).to_f >= min.to_f }
               when "role" then Permissions.rank(role_of(c)) >= Permissions.rank(v.to_s)
               when "license" then licensed?(c, v.to_s)
               when "rules"
                 Array(v).all? do |r|
                   hook = @defs.hooks[:access_rules][r.to_s] or next false
                   res = guarded("extraction_access_rule #{r}") { hook.call(c, dep, api) }
                   return [false, res] if res.is_a?(String)

                   res == true
                 end
               when "any" then Array(v).any? { |s| meets(c, dep, s)[0] }
               else false
               end
          next if ok

          why = k.to_s == "license" ? "You need a licence to work #{dep.name}." : "#{dep.name.sub(/\A./, &:upcase)} isn't open to you."
          return [false, why]
        end
        [true, nil]
      end

      def licensed?(c, ref)
        return c.flag?(ref) unless ref.include?(":")

        c.respond_to?(:items) && c.items.any? { |i| i.proto_id == ref }
      end

      # Whether this world has money at all (without currencies, fees and
      # running costs are free).
      def money? = YamiMUD.best_effort("extraction: money") { !@engine.economy.defs.currencies.empty? } ? true : false

      # The fee for a cycle of `units` (nil: free). [amount, currency, payee]
      def fee_for(c, dep, units)
        f = dep["fee"] or return nil
        return nil unless money?
        return nil if owner_of?(c, dep) || staff?(c)

        amount = f["amount"].to_f * (f["per"].to_s == "cycle" ? 1 : units)
        return nil unless amount.positive?

        eco = @engine.economy
        cur = f["currency"] || YamiMUD.best_effort("extraction: currency") { eco.default_currency(c) }
        return nil unless cur

        payee = case (to = (f["to"] || dep["owner"]).to_s)
                when /\Ac:/ then YamiMUD.best_effort("extraction: payee") { eco.payee(to.delete_prefix("c:")) }
                end
        [amount.ceil, cur.to_s, payee]
      end

      # Other systems' charges on what is taken (a territory's royalties):
      #   register_fee_source(:territory) { |character, deposit, units, room, machine| [[amount, currency, payee, sink, label], ...] }
      # payee: an actor or account id (nil: the money leaves the economy).
      # Charged with the deposit's own fee, in the same transaction as the
      # delivery (by hand), or with a machine's running costs.
      def register_fee_source(name, &blk)
        raise ArgumentError, "register_fee_source needs a block" unless blk

        fee_sources[name.to_s] = blk
      end

      def unregister_fee_source(name) = fee_sources.delete(name.to_s)
      def fee_sources = (@fee_sources ||= {})

      # [[amount, currency, payee, sink, label], ...] for `units` taken.
      def extra_fees(c, dep, units, room: nil, machine: nil)
        return [] if fee_sources.empty? || units.to_i <= 0 || c.nil? || !money?

        room ||= machine&.location.is_a?(Room) ? machine.location : (c.respond_to?(:room) ? c.room : nil)
        fee_sources.flat_map do |name, blk|
          list = guarded("extraction fee source #{name}") { blk.call(c, dep, units.to_i, room, machine) }
          Array(list).select { |f| f.is_a?(Array) && f[0].to_i.positive? && f[1] }
                     .map { |amt, cur, payee, sink, label| [amt.to_i, cur.to_s, payee, (sink || "extraction:#{name}").to_s, label || name.to_s] }
        end
      end

      # Every per-unit charge for `units` (the deposit's fee unless it is
      # per cycle, and other systems'): [[amount, currency, payee, sink, label]].
      def unit_fees(c, dep, units)
        list = []
        if dep.dig_fee("per").to_s != "cycle" && (f = fee_for(c, dep, units))
          list << [f[0], f[1], f[2], "extraction:#{dep.id}", "the fee to work #{dep.name}"]
        end
        list + extra_fees(c, dep, units)
      end

      # Takes the per-unit charges for what was delivered (raises
      # ValidationError when they can't be paid).
      def pay_unit_fees!(c, dep, units)
        return 0 unless units.positive?

        unit_fees(c, dep, units).sum do |amount, cur, payee, sink, label|
          @engine.economy.charge(c, cur, amount, to: payee, sink: sink, by: c)
          amount
        rescue ValidationError => e
          raise ValidationError, "You can't pay #{label} (#{e.message})."
        end
      end

      # Takes the fee (raises ValidationError when it can't be paid).
      def pay_fee!(c, dep, units)
        amount, cur, payee = fee_for(c, dep, units)
        return 0 unless amount

        @engine.economy.charge(c, cur, amount, to: payee, sink: "extraction:#{dep.id}", by: c)
        amount
      rescue ValidationError => e
        raise ValidationError, "You can't pay the fee to work #{dep.name} (#{e.message})."
      end

      # Every check for working a deposit from where the character stands
      # (raises ValidationError). Not the extractor limit (Extracting).
      def check_access!(c, dep)
        room = c.room
        why = world_refusal(room)
        raise ValidationError, why if why
        raise ValidationError, "That isn't here." unless at?(dep, room)
        raise ValidationError, "You don't know of any such deposit here." unless perceives?(c, dep)
        raise ValidationError, "#{dep.name.sub(/\A./, &:upcase)} is worked out for good." if dep.exhausted?

        ok, why = access_ok(c, dep)
        raise ValidationError, why unless ok
      end
    end
  end
end
