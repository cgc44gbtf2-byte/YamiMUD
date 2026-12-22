# frozen_string_literal: true

module YamiMUD
  module RPG
    # Raised when a resource cannot cover a cost (or a reservation).
    class InsufficientResource < ValidationError
      attr_reader :resource, :needed, :available

      def initialize(msg, resource: nil, needed: nil, available: nil)
        super(msg)
        @resource = resource
        @needed = needed
        @available = available
      end
    end

    # Resource operations of a Transaction (mixed in). Every operation
    # first settles the resource (brings its value up to now), so changes
    # apply to the true current value; all of them are undone together if
    # anything in the transaction fails.
    module ResourceOps
      MAX_RESERVATIONS = 32

      # Spends `amount` (>= 0). Not enough available (above the minimum, after
      # reservations) raises InsufficientResource, unless partial: true (then
      # spends what there is). Returns the amount spent.
      def consume(res, amount, partial: false)
        id, d = res!(res)
        amt = amount!(amount, "#{d.name} cost")
        v = rtouch(id)
        room = v - @block.reserved(id, @lib.now) - d.min
        if amt > room + 1e-9
          raise InsufficientResource.new("You do not have enough #{d.name.downcase} (#{fmt(d, room)} of #{fmt(d, amt)}).", resource: id, needed: amt, available: [room, 0].max) unless partial

          amt = [room, 0].max
        end
        put(id, v - amt, used: amt.positive?)
        note { "#{id} -#{fmt(d, amt)}" }
        @result = amt
      end

      # Adds up to `amount` (>= 0), never above the effective maximum.
      # Returns the amount actually restored.
      def restore(res, amount)
        id, d = res!(res)
        amt = amount!(amount, "#{d.name} amount")
        v = rtouch(id)
        nv = [v + amt, @block.max(id)].min
        nv = v if nv < v # already above a lowered maximum: restoring takes nothing away
        put(id, nv)
        note { "#{id} +#{fmt(d, nv - v)}" }
        @result = nv - v
      end

      def set_resource(res, value)
        id, d = res!(res)
        v = RPG.number(value, d.name)
        m = @block.max(id)
        raise ValidationError, "#{d.name} must be within #{fmt(d, d.min)}..#{fmt(d, m)}" unless v.between?(d.min, m)

        rtouch(id)
        put(id, v)
        note { "#{id}=#{fmt(d, v)}" }
        @result = v
      end

      # Sets aside `amount` under `token` (e.g. a spell being prepared): it
      # stays in the value but cannot be spent elsewhere until committed,
      # released or expired (ttl seconds).
      def reserve(res, amount, token:, ttl: nil)
        id, d = res!(res)
        amt = amount!(amount, "#{d.name} reservation")
        raise ValidationError, "a reservation needs a positive amount" unless amt.positive?

        tok = token.to_s
        raise ValidationError, "bad reservation token #{tok.inspect}" unless Modifier::TOKEN.match?(tok)

        ttl = ttl && RPG.number(ttl, "ttl")
        raise ValidationError, "ttl must be positive" if ttl && !ttl.positive?

        v = rtouch(id)
        now = @lib.now
        st = @block.resource_state(id) || {}
        live = (st["rsv"] || {}).reject { |_, (_, exp)| exp && exp <= now }
        raise ValidationError, "#{tok} is already reserved" if live.key?(tok)
        raise ValidationError, "at most #{MAX_RESERVATIONS} reservations per resource" if live.size >= MAX_RESERVATIONS

        room = v - live.sum { |_, (a, _)| a } - d.min
        raise InsufficientResource.new("You do not have enough #{d.name.downcase} (#{fmt(d, [room, 0].max)} of #{fmt(d, amt)}).", resource: id, needed: amt, available: [room, 0].max) if amt > room + 1e-9 # (1.0.13: as the consume refusal says it, not "to set aside")

        @block.change_resource!(id) { |s| s["rsv"] = live.merge(tok => [amt, ttl && now + ttl]) }
        note { "#{id} reserve #{tok} #{fmt(d, amt)}" }
        @result = amt
      end

      def release(res, token)
        id, = res!(res)
        rtouch(id)
        amt = take_reservation(id, token)
        note { "#{id} release #{token}" }
        @result = amt
      end

      # Spends a reservation (all of it, or `amount` of it: the rest is
      # released). Returns the amount spent.
      def commit_reservation(res, token, amount = nil)
        id, d = res!(res)
        v = rtouch(id)
        held = take_reservation(id, token)
        amt = amount.nil? ? held : amount!(amount, "#{d.name} amount")
        raise ValidationError, "#{token} holds only #{fmt(d, held)}" if amt > held + 1e-9

        put(id, [v - amt, d.min].max, used: amt.positive?)
        note { "#{id} commit #{token} -#{fmt(d, amt)}" }
        @result = amt
      end

      # Individual base maximum and capacity progression. The current value
      # follows the resource's capacity policy.
      def modify_max(res, base: nil, progression: nil, add_progression: nil)
        id, d = res!(res)
        rtouch(id)
        @block.change_resource!(id) do |st|
          if base
            b = RPG.number(base, "#{d.name} maximum")
            raise ValidationError, "#{d.name} maximum must be within #{fmt(d, d.min)}..#{fmt(d, d.limit)} and above the minimum" unless b > d.min && b <= d.limit

            st["base"] = b
          end
          if base == false
            st.delete("base")
          end
          p = progression.nil? ? nil : RPG.number(progression, "capacity progression")
          p = (st["prog"] || 0.0) + RPG.number(add_progression, "capacity progression") if add_progression
          if p
            p.zero? ? st.delete("prog") : st["prog"] = p
          end
        end
        @block.invalidate_resource!(id)
        @block.settle!(id, @lib.now) # applies the capacity policy now
        note { "#{id} max base=#{base.inspect} prog=#{(progression || add_progression).inspect}" }
        @result = @block.max(id)
      end

      # Explicit recovery pulses (a potion that "regenerates 30 seconds' worth").
      def apply_regeneration(res, seconds)
        id, = res!(res)
        s = amount!(seconds, "seconds")
        mode, q, interval, = @block.rates(id)
        per = mode == "interval" ? q / interval : q
        @result = restore(id, per * s)
      end

      def apply_decay(res, seconds)
        id, d = res!(res)
        s = amount!(seconds, "seconds")
        v = rtouch(id)
        loss = @block.rates(id)[3] * s
        nv = [v - loss, d.min].max
        put(id, nv)
        note { "#{id} decay #{s}s" }
        @result = v - nv
      end

      # Back to the starting value with no individual maximum.
      def reset_resource(res)
        id, = res!(res)
        rtouch(id)
        @block.change_resource!(id, &:clear)
        @block.invalidate_resource!(id)
        note { "#{id} reset" }
      end

      # Gives (or takes away) one resource for this entity.
      def omit_resource(res, omitted = true)
        id = @lib.resource_id(res)
        rtouch(id) if @block.has_resource?(id)
        @block.omit_resource!(id, omitted)
        # Giving an NPC a resource its prototype does not list: its own
        # state makes it have one (starting at its start value).
        unless omitted || @block.has_resource?(id)
          @block.change_resource!(id) { |st| st.merge!("v" => @block.start_value(id), "t" => @lib.now, "m" => @block.max(id)) }
          (@rtouched ||= {})[id] = @block.current(id)
        end
        note { "#{omitted ? 'omit' : 'restore'} resource #{id}" }
      end

      # Brings a resource up to now (after a rate changed) without changing it.
      def settle(res)
        id, = res!(res)
        rtouch(id)
      end

      def validate_resources!
        @block.invalidate_resources! if @touched && @lib.stat_linked_resources?
        rtouched.each_key do |id|
          next unless @block.has_resource?(id)

          v = @block.current(id)
          raise ValidationError, "#{id} is not a valid number" unless v.finite?
        end
      end

      private

      def res!(res)
        id = @lib.resource_id(res)
        res_have!(id)
        [id, defs.resource(id)]
      end

      def res_have!(id)
        raise ValidationError, "#{entity.name} has no #{defs.resource(id).name}" unless @block.has_resource?(id)
      end

      def amount!(v, what)
        f = RPG.number(v, what)
        raise ValidationError, "#{what} cannot be negative" if f.negative?

        f
      end

      # Settles a resource (once per transaction) and notes its value
      # before. Returns the current value.
      def rtouch(id)
        return @block.current(id) if @rtouched&.key?(id)

        now = @lib.now
        before = @block.current(id, now)
        (@rtouched ||= {})[id] = before
        @block.settle!(id, now)
      end

      def put(id, value, used: false)
        now = @lib.now
        @block.change_resource!(id) do |st|
          st["v"] = value.to_f
          st["t"] = now
          st["m"] = @block.max(id)
          st["a"] = now if st["v"] >= st["m"] # full: interval recovery restarts
          st["u"] = now if used
        end
      end

      def take_reservation(id, token)
        now = @lib.now
        st = @block.resource_state(id) || {}
        held = st.dig("rsv", token.to_s)
        raise ValidationError, "no reservation #{token}" if held.nil? || (held[1] && held[1] <= now)

        @block.change_resource!(id) do |s|
          s["rsv"] = s["rsv"].reject { |k, (_, exp)| k == token.to_s || (exp && exp <= now) }
          s.delete("rsv") if s["rsv"].empty?
        end
        held[0]
      end

      def fmt(d, v)
        r = v.to_f.round(d.decimals)
        d.decimals.zero? ? r.round.to_s : r.to_s
      end
    end
  end
end
