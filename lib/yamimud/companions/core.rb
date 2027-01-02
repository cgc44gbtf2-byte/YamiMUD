# frozen_string_literal: true

module YamiMUD
  module Companions
    # Definitions in use, the index of owners, companion data, requirements,
    # costs, guarded changes and events (mixed into Companions::System).
    #
    # Companion data (entity.companion_data), saved with the entity:
    #   "t" template, "o" owner id, "on" owner name, "s" status (active,
    #   stowed, stored, recovering, dead), "m" mode, "f" following,
    #   "p" personality, "lvl", "xp", "gb" growth bonus, "ab" learned
    #   abilities, "mu" mastery {ability => uses}, "bd" bond, "bm" milestones
    #   reached, "cr" care {need => [value, at]}, "ev" evolution history,
    #   "rb" rebirths, "as" ascension tier, "aug" augmentations, "bound",
    #   "tmp" a summon {id, until}, "sync", "rec" recovery, "store" storage,
    #   "tr" training counts, "gen" generation, "bc" breeding cooldown,
    #   "wage" a contract, "ctl" temporary control, "h" ownership history.
    module Core
      MOD_SOURCE = "companion"
      STATUS = %w[active stowed stored recovering dead].freeze

      def cd(e) = e.companion_data
      def companion?(e) = !e.nil? && e.respond_to?(:companion_data?) && e.companion_data? && !e.companion_data["t"].nil?
      def template_of(c) = @defs.template(cd(c)["t"])
      def category_of(c) = (t = template_of(c)) && @defs.category(t["category"])
      def owner_id(c) = cd(c)["o"]
      def status(c) = cd(c)["s"] || "active"
      def temporary?(c) = !cd(c)["tmp"].nil?

      # The owner if online (characters are found by id among players).
      def owner_of(c)
        id = owner_id(c) or return nil
        world.players.find { |p| p.id == id }
      end

      def owns?(actor, c)
        return false unless actor && companion?(c)

        o = owner_id(c)
        return true if o && o == actor.id
        if (ctl = cd(c)["ctl"]) && ctl["id"] == actor.id && ctl["until"].to_f > wall_now
          return true
        end
        return false unless policy("shared_account") && o && actor.respond_to?(:account_name)

        owner = world.players.find { |p| p.id == o }
        owner && owner.account_name == actor.account_name
      end

      # -- the index ---------------------------------------------------------------------------

      def reindex!
        @by_owner.clear
        @ctl&.clear
        each_companion { |c| index(c) }
        each_companion { |c| refresh(c) }
      end

      def each_companion
        world.each_entity { |e| yield e if (e.is_a?(Mobile) || e.is_a?(Vehicle)) && companion?(e) }
      end

      def index(c)
        if (ctl = cd(c)["ctl"]) && ctl["until"].to_f > wall_now
          (@ctl ||= Hash.new { |h, k| h[k] = {} })[ctl["id"]][c.id] = true
        end
        o = owner_id(c) or return
        @by_owner[o][c.id] = true
      end

      def unindex(c, owner = owner_id(c))
        return unless owner

        @by_owner[owner].delete(c.id)
        @by_owner.delete(owner) if @by_owner[owner].empty?
      end

      def companions_of(owner, statuses = nil)
        ids = @by_owner.key?(owner.id) ? @by_owner[owner.id].keys : []
        list = ids.filter_map { |id| (e = world.find(id)) && companion?(e) && owner_id(e) == owner.id ? e : nil }
        statuses ? list.select { |c| Array(statuses).include?(status(c)) } : list
      end

      def active_companions(owner) = companions_of(owner, "active")

      # A companion of the actor's by name, keyword or number ("2").
      # `control: false` finds only the actor's own companions; by default a
      # companion lent to them (temporary control) is found too.
      def find_companion(actor, word, statuses = nil, control: true)
        list = companions_of(actor, statuses)
        list += controlled_by(actor) if control
        w = word.to_s.strip.downcase
        return list.first if w.empty? && list.size == 1
        return (list[w.to_i - 1] if w.to_i.between?(1, list.size)) if w.match?(/\A\d+\z/)

        list.find { |c| c.name.downcase == w } || list.find { |c| c.name.downcase.include?(w) } ||
          list.find { |c| c.respond_to?(:keywords) && Array(c.keywords).any? { |k| k.start_with?(w) } }
      end

      # Permanent changes (equipment, abilities, evolution, rebirth,
      # synchronization, training, storage, trade, release) are its owner's
      # alone: temporary control lets someone command a companion, nothing
      # more.
      def require_owner!(actor, c)
        return if actor && companion?(c) && owner_id(c) == actor.id

        raise ValidationError, "#{c.name} isn't yours: only its owner can do that."
      end

      def controlled_by(actor)
        return [] unless @ctl&.key?(actor.id)

        @ctl[actor.id].keys.filter_map do |id|
          c = world.find(id)
          ctl = c && companion?(c) ? cd(c)["ctl"] : nil
          ctl && ctl["id"] == actor.id && ctl["until"].to_f > wall_now && owner_id(c) != actor.id ? c : (@ctl[actor.id].delete(id) && nil)
        end
      end

      # -- requirements ------------------------------------------------------------------------

      # [met, why] for a condition object: companion keys here (level,
      # bond, template, trust, target health...), everything else is
      # Gear::Conditions on `subject` (the companion, or the actor).
      def check_req(cond, subject, companion: nil, actor: nil, target: nil, depth: 0)
        return [true, nil] if cond.nil? || (cond.respond_to?(:empty?) && cond.empty?)
        return [false, "conditions nested too deeply"] if depth > 8
        return [false, "bad condition"] unless cond.is_a?(Hash)

        cond.each do |k, v|
          ok, why = case k
                    when "all" then all_req(Array(v), subject, companion, actor, target, depth)
                    when "any"
                      reasons = []
                      met = Array(v).any? do |x|
                        o, w = check_req(x, subject, companion: companion, actor: actor, target: target, depth: depth + 1)
                        reasons << w unless o
                        o
                      end
                      met ? [true, nil] : [false, "one of: #{reasons.compact.join('; or ')}"]
                    when "not"
                      o, = check_req(v, subject, companion: companion, actor: actor, target: target, depth: depth + 1)
                      o ? [false, "not that"] : [true, nil]
                    when *COMPANION_CONDS then companion_req(k, v, cond, companion, actor, target)
                    when *Gear::Conditions::MODIFIER_KEYS then [true, nil]
                    else
                      subject ? Gear::Conditions.check(@engine, subject, { k => v }.merge(cond.slice(*Gear::Conditions::MODIFIER_KEYS))) : [false, "nobody to check #{k}"]
                    end
          return [false, why] unless ok
        end
        [true, nil]
      end

      def all_req(list, subject, companion, actor, target, depth)
        list.each do |x|
          ok, why = check_req(x, subject, companion: companion, actor: actor, target: target, depth: depth + 1)
          return [false, why] unless ok
        end
        [true, nil]
      end

      def companion_req(k, v, cond, c, actor, target)
        num = ->(x) { x.is_a?(Hash) ? x : { "min" => x } }
        range = lambda do |val, spec, what|
          h = num.(spec)
          return [false, "#{what} #{h['min']} or more"] if h["min"] && val.to_f < h["min"].to_f
          return [false, "#{what} at most #{h['max']}"] if h["max"] && val.to_f > h["max"].to_f

          [true, nil]
        end
        case k
        when "level" then c ? range.(cd(c)["lvl"].to_i, v, "level") : [false, "no companion"]
        when "bond" then c ? range.(cd(c)["bd"].to_f, v, "bond") : [false, "no companion"]
        when "bond_milestone"
          c && Array(cd(c)["bm"]).include?(v.to_s) ? [true, nil] : [false, "a bond of #{v}"]
        when "template" then c && Array(v).map(&:to_s).include?(cd(c)["t"]) ? [true, nil] : [false, "the right kind"]
        when "category" then c && Array(v).map(&:to_s).include?(template_of(c)&.[]("category")) ? [true, nil] : [false, "the right kind"]
        when "stage" then c && Array(v).map(&:to_s).include?(c["stage"].to_s) ? [true, nil] : [false, "the right stage"]
        when "ascension" then c ? range.(cd(c)["as"].to_i, v, "ascension") : [false, "no companion"]
        when "rebirths" then c ? range.(cd(c)["rb"].to_i, v, "rebirths") : [false, "no companion"]
        when "evolved" then c && Array(cd(c)["ev"]).include?(v.to_s) ? [true, nil] : [false, "to have been a #{v}"]
        when "ability" then c && Array(cd(c)["ab"]).include?(v.to_s) ? [true, nil] : [false, "to know #{v}"]
        when "companion_stat"
          c ? range.(rpg.value(c, v["stat"]).to_f, v, v["stat"].to_s) : [false, "no companion"]
        when "trust"
          t = target && actor ? trust_of(target, actor) : 0
          range.(t, v, "trust")
        when "health_below", "health_above"
          e = target || c or return [false, "nothing to check"]
          pct = health_pct(e)
          k == "health_below" ? (pct < v.to_f ? [true, nil] : [false, "#{e.name} must be weaker (below #{v}%)"]) : (pct > v.to_f ? [true, nil] : [false, "above #{v}% health"])
        when "wild" then (target && !companion?(target)) == (v == true) ? [true, nil] : [false, v ? "a wild creature" : "a companion"]
        when "species" then target && Array(v).map(&:to_s).include?(target.respond_to?(:proto_id) ? target.proto_id.to_s : "") ? [true, nil] : [false, "the right species"]
        when "owned_by_actor" then c && actor && owns?(actor, c) == (v == true) ? [true, nil] : [false, "ownership"]
        else
          blk = @defs.hooks.fetch(:conditions, {})[k] and return [YamiMUD.best_effort("companion condition") { blk.call(c, actor, @engine.api) } ? true : false, k]
          [false, "unknown condition #{k}"]
        end.then { |r| r || [true, nil] }
      end

      def health_pct(e)
        return 100.0 unless combat.enabled?

        YamiMUD.best_effort("companions: health") { combat.health_pct(e) } || 100.0
      end

      # -- costs -------------------------------------------------------------------------------

      # A cost in words ("20 crowns, 1 raw meat, 10 energy").
      def costs_text(costs)
        return "nothing" if costs.nil? || costs.empty?

        parts = (costs["money"] || {}).map { |cur, n| "#{n.to_f.ceil} #{cur}" }
        parts += Array(costs["items"]).map { |i| "#{i['qty'] || 1} #{world.prototype(i['proto'])&.data&.[]('name') || i['proto']}" }
        parts += (costs["resources"] || {}).map { |r, n| "#{n} #{r}" }
        parts.join(", ")
      end

      # Pays a cost inside the current economy unit: money (to `payee`, an
      # account, or out of the economy), items set aside (destroyed when the
      # unit commits), resources consumed (restored if it fails).
      def pay!(actor, costs, payee: nil, sink: "companions", meta: {})
        return if costs.nil? || costs.empty?

        (costs["money"] || {}).each do |cur, n|
          eco.charge(actor, cur, n.to_f.ceil, to: payee, sink: sink, meta: meta)
        end
        Array(costs["items"]).each { |i| consume_items!(actor, i["proto"], (i["qty"] || 1).to_i) }
        (costs["resources"] || {}).each do |res, n|
          have = rpg.resource_value(actor, res)
          raise ValidationError, "You lack the #{res} (#{n} needed)." if have.nil? || have.to_f < n.to_f

          rpg.consume(actor, res, n.to_f)
          eco.on_rollback { YamiMUD.best_effort("companions: refund") { rpg.restore(actor, res, n.to_f) } }
        end
      end

      def carried(actor, proto) = actor.items.select { |i| i.proto_id == proto && !(gear.enabled? && Gear::ItemData.worn?(i)) }
      def carried_qty(actor, proto) = carried(actor, proto).sum { |i| gear.enabled? ? Gear::ItemData.qty(i) : 1 }

      def consume_items!(actor, proto, n)
        have = carried(actor, proto)
        total = have.sum { |i| Gear::ItemData.qty(i) }
        name = world.prototype(proto)&.data&.[]("name") || proto
        raise ValidationError, "You need #{n > 1 ? "#{n} of " : ''}#{name}." if total < n

        left = n
        have.each do |i|
          q = [Gear::ItemData.qty(i), left].min
          eco.set_aside(i, q)
          left -= q
          break if left <= 0
        end
      end

      def payee_for(npc)
        return nil unless npc && gear.enabled?

        shop = YamiMUD.best_effort("companions: shop") { gear.shop_of(npc) }
        shop ? eco.merchant_account(shop) : nil
      end

      def npc_here(actor, protos)
        return nil if Array(protos).empty?

        actor.room&.contents&.find { |x| x.is_a?(Mobile) && Array(protos).include?(x.proto_id) && !companion?(x) }
      end

      # -- guarded changes and events ----------------------------------------------------------

      # A companion's data (and its owner index) comes back as it was if the
      # economy unit fails.
      def guard(c)
        return unless eco.in_unit?

        had = c.companion_data? ? Gear.deep_copy(cd(c)) : nil
        owner = owner_id(c)
        eco.on_rollback do
          unindex(c)
          had ? (c.companion_data = had) : (c.companion_data = nil)
          index(c) if owner && companion?(c)
          refresh(c) if c.world
        end
      end

      # A base statistic set, set back if the unit fails.
      def set_base!(c, stat, value)
        b = rpg.block(c) or return
        was = b.base(stat.to_s)
        rpg.set_base(c, stat, value)
        eco.on_rollback { YamiMUD.best_effort("companions: stat back") { rpg.set_base(c, stat, was) } } if eco.in_unit?
      end

      def emit(name, **payload)
        if eco.in_unit?
          eco.after_commit { @engine.events.publish(name, payload) }
        else
          @engine.events.publish(name, payload)
        end
        protocol_dirty(payload[:owner]) if payload[:owner]
      end

      # One timer of a kind per companion (a new one replaces the old).
      def timer(c, kind, delay, &blk)
        t = (@timers ||= {})[c.id] ||= {}
        t[kind]&.cancel!
        t[kind] = @engine.scheduler.after([delay.to_f, 0.05].max, owner: :companions, name: "companion.#{kind}") do
          @timers[c.id]&.delete(kind)
          @timers.delete(c.id) if @timers[c.id]&.empty?
          blk.call if c.world || kind == :expire
        end
      end

      def cancel_timer(c, kind)
        (t = @timers&.[](c.id)) or return
        t.delete(kind)&.cancel!
        @timers.delete(c.id) if t.empty?
      end

      def stop_timers(c)
        (t = @timers&.delete(c.id)) or return
        t.each_value(&:cancel!)
      end

      def timers_of(c) = (@timers&.[](c.id) || {}).keys

      def tell(e, text) = e.respond_to?(:send_text) && Presentation::Categories.about("companion") { e.send_text(text) }
      def dirty(c) = world.mark_dirty(c)

      def history!(c, how, to = nil)
        h = (cd(c)["h"] ||= [])
        h << { "at" => wall_now.round, "how" => how.to_s, "to" => to&.id, "name" => to&.name }.compact
        h.shift while h.size > 20
      end

      # A new entity from a prototype, put somewhere; gone again if the
      # current economy unit fails.
      def spawn_entity(proto, room)
        e = world.spawn(proto, into: room)
        eco.on_rollback { world.destroy(e) if e.world } if eco.in_unit?
        e
      end

      # What is derived from companion data, never saved separately: the
      # "companion" flag and owner, bond and stage props appearance effects
      # read, its combat behavior, passive abilities as modifiers, mount
      # ownership while it may be ridden, its template's appearance effects.
      def refresh(c)
        return unless companion?(c)

        t = template_of(c)
        c.set_flag("companion") unless c.flag?("companion")
        c["owner"] = owner_id(c) if c["owner"] != owner_id(c)
        c["bond"] = cd(c)["bd"].to_f.round(2) if c["bond"] != cd(c)["bd"].to_f.round(2)
        stage = t&.[]("props")&.[]("stage") || cd(c)["t"]
        c["stage"] = stage if c["stage"] != stage
        (t&.[]("props") || {}).each { |k, v| c[k] = v if k != "stage" && c[k] != v }
        c["layout"] = t["layout"] if t&.[]("layout") && c["layout"] != t["layout"]
        cb = combat_behavior_for(c)
        c["combat_behavior"] = cb if c["combat_behavior"] != cb
        apply_passives(c)
        mount_rights(c)
        (c.instance_variable_set(:@runtime_disabled, true) && disable_npc_ai(c)) unless c.instance_variable_get(:@runtime_disabled)
      end

      # A rideable companion is its owner's mount (the vehicle system's
      # ownership) while its template's `mount` condition holds (a level,
      # a bond); released, that ownership goes with it.
      def mount_rights(c)
        vs = @engine.vehicles
        return unless vs.enabled? && vs.controllable?(c)

        want = nil
        if companion?(c) && cd(c)["on"] && status(c) != "dead"
          ok, = check_req(template_of(c)&.[]("mount"), c, companion: c)
          want = "c:#{cd(c)['on'].downcase}" if ok
        end
        have = vs.own(c)["o"]
        return if have == want

        YamiMUD.best_effort("companions: mount") do
          if want
            vs.set_owner(c, want, by: "companions")
            c["mount_owner"] = want
          elsif have && have == c["mount_owner"]
            vs.clear_owner(c, by: "companions")
            c["mount_owner"] = nil
          end
        end
      end

      # A companion isn't run by its prototype's behaviours or mind: its
      # owner and its mode decide (released, it is an NPC again).
      def disable_npc_ai(c)
        c.runtime[:disabled_behaviors] = Set.new(c.behaviors) if c.respond_to?(:runtime) && c.respond_to?(:behaviors)
        @engine.brain&.detach(c) if c.is_a?(Mobile)
      end

      def enable_npc_ai(c)
        c.runtime.delete(:disabled_behaviors) if c.respond_to?(:runtime)
        c.instance_variable_set(:@runtime_disabled, nil)
        @engine.brain&.attach(c) if c.is_a?(Mobile) && c.world
      end
    end
  end
end
