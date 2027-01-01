# frozen_string_literal: true

module YamiMUD
  module Environs
    # What someone is made of and wears, as far as environments go (mixed into
    # System): what they breathe, which movement capabilities they have, what
    # protects them. It is put together from
    #
    #   the prototype of an NPC, companion or vehicle   props "environment"
    #   worn equipment that works                       gear props "environment"
    #   environment traits whose condition holds        species, transformations,
    #       skills, combat states, equipment sets, flags ... (Gear::Conditions)
    #   what a spell, drink or script gave for a while   environs.grant
    #
    # Nobody passes theirs on: a character's protection is not their
    # companion's, nor their mount's.
    module Body
      # protects {what => how much}, blocks {what => share 0..1}, breathes, grants
      # (capabilities), immune (exposures), swim and buoyancy, and the items
      # with air of their own.
      Outfit = Struct.new(:protects, :blocks, :breathes, :grants, :immune, :buoyancy, :swim, :air, :parachute, :tether, :gravity, :ways, keyword_init: true)

      GRANTS = "environs" # (the character's or NPC's prop: what was given for a while, exposure levels)

      def outfit(e)
        t = clock
        hit = @outfits[e]
        return hit[1] if hit && hit[0] > t

        @outfits.clear if @outfits.size > 20_000
        o = make_outfit(e)
        @outfits[e] = [t + 1.0, o]
        o
      end

      # A body that is not in the world (Preview): its outfit is given.
      def with_outfit(e, outfit)
        @outfits[e] = [Float::INFINITY, outfit]
        yield
      ensure
        @outfits.delete(e)
      end

      # Something they wear or are has changed.
      def outfit_changed(e) = @outfits.delete(e)

      def make_outfit(e)
        o = Outfit.new(protects: Hash.new(0.0), blocks: Hash.new(0.0), breathes: [], grants: {}, immune: [], buoyancy: 0.0, swim: 1.0, air: [],
                       parachute: false, tether: false, gravity: nil, ways: {})
        wear(o, born(e), "nature")
        worn(e).each do |item, view|
          h = item_data(item, view) or next
          wear(o, h, item.name)
          o.air << item if h["air"]
          o.parachute ||= h["parachute"] == true
          o.tether ||= h["tether"] == true
          o.gravity = h["gravity"].to_f if h["gravity"]
        end
        @defs.traits.each { |tr| wear(o, tr, tr.name) if trait?(e, tr) }
        granted(e).each_key { |id| o.grants[id] ||= "granted" }
        o.breathes = ["air"] if o.breathes.empty?
        o
      end

      def wear(o, h, from)
        return unless h

        h["protects"]&.each { |k, v| o.protects[k] += v.to_f }
        h["blocks"]&.each { |k, v| o.blocks[k] = 1.0 - ((1.0 - o.blocks[k]) * (1.0 - v.to_f.clamp(0, 1))) }
        o.breathes |= Array(h["breathes"]) if h["breathes"]
        Array(h["grants"]).each { |c| o.grants[c] ||= from }
        o.immune |= Array(h["immune"]) if h["immune"]
        o.buoyancy += h["buoyancy"].to_f if h["buoyancy"]
        o.swim *= h["swim"].to_f if h["swim"]
      end

      # What a prototype says of its kind; a character has none.
      def born(e)
        return nil if e.is_a?(Character)

        data = e["environment"]
        return data if data.is_a?(Hash)

        pid = e.respond_to?(:proto_id) ? e.proto_id : nil
        d = pid && world.prototype(pid)&.data&.dig("props", "environment")
        d.is_a?(Hash) ? d : nil
      end

      def worn(e)
        return {} unless @engine.gear.enabled? && e.respond_to?(:gear_state)

        @engine.gear.worn_items(e).each_key.to_h { |i| [i, @engine.gear.view(i)] }.select { |_, v| v.functional }
      end

      # The environment data of an item: in its gear's props (as advanced,
      # enhanced and set with stones), or in its own props without gear.
      def item_data(item, view = nil)
        view ||= @engine.gear.enabled? ? @engine.gear.view(item) : nil
        h = view&.props&.[]("environment") || item["environment"]
        h.is_a?(Hash) ? h : nil
      end

      def trait?(e, trait)
        cond = trait["when"] or return false
        Gear::Conditions.met?(@engine, e, cond)
      end

      # -- given for a while -------------------------------------------------------------------------

      def mine(e) = (h = e[GRANTS]).is_a?(Hash) ? h : {}

      # {capability => [until (epoch) or nil, source]}
      def granted(e)
        list = mine(e)["grants"]
        return {} unless list.is_a?(Hash)

        t = wall
        list.select { |_, v| v.is_a?(Array) && (v[0].nil? || v[0].to_f > t) }
      end

      # Gives a movement capability for `seconds` (nil: until it is taken back).
      def grant(e, capability, seconds: nil, source: "script")
        raise ValidationError, "there is no movement capability #{capability}" unless @defs.capability(capability.to_s)

        change_mine(e) { |h| (h["grants"] = granted(e))[capability.to_s] = [seconds && (wall + seconds.to_f).round(2), source.to_s[0, 60]] }
        @engine.scheduler.after(seconds.to_f + 0.05, owner: e, name: "environment grant") { changed(e) if e.world } if seconds
        changed(e)
        true
      end

      def revoke(e, capability = nil, source: nil)
        before = granted(e)
        left = before.reject { |id, (_, from)| (capability.nil? || id == capability.to_s) && (source.nil? || from == source.to_s) }
        return false if left.size == before.size

        change_mine(e) { |h| left.empty? ? h.delete("grants") : h["grants"] = left }
        changed(e)
        true
      end

      def change_mine(e)
        h = JSON.parse(JSON.generate(mine(e)))
        yield h
        h.empty? ? e.delete_prop(GRANTS) : e[GRANTS] = h
      end

      # -- breathing -----------------------------------------------------------------------------------

      # How someone gets their breath in a place: [:natural | :thin | :supply | :none, share, the item].
      def breathing(e, place)
        o = outfit(e)
        return [:natural, 1.0, nil] if o.breathes.include?("none") || !on?("oxygen")

        what, share = breath_of(place)
        if what && o.breathes.include?(what)
          low = what == "water" ? policy("water_oxygen_min").to_f : policy("oxygen_min").to_f
          pct = share * 100.0
          return [:natural, share, nil] if pct >= (what == "water" ? low : policy("oxygen_thin").to_f)
          return [:thin, share, nil] if pct >= low && !supply(o)
        end
        item = supply(o)
        item ? [:supply, 1.0, item] : [:none, share.to_f, nil]
      end

      # A worn tank or bottle with air left.
      def supply(o) = o.air.find { |i| i.world && air_left(i).positive? }

      def air_capacity(item) = (item_data(item)&.dig("air", "seconds")).to_f
      def air_left(item) = (item["air_left"] || air_capacity(item)).to_f.clamp(0.0, air_capacity(item))

      def use_air(item, seconds)
        left = [air_left(item) - seconds, 0.0].max
        item["air_left"] = left.round(1)
        left
      end

      def fill_air(item) = item.delete_prop("air_left")

      # -- weight and buoyancy ------------------------------------------------------------------------

      # What gravity makes of weight (mass stays what it is): for encumbrance.
      def weight_factor(e)
        return 1.0 unless active? && on?("gravity") && e.respond_to?(:room) && e.room

        p = place_of(e) or return 1.0
        p.water? && p.medium == "underwater" ? [p.num("gravity") * 0.5, 0.0].max : p.num("gravity")
      end

      # Positive: rises. Weight pulls down, a filled vest holds up.
      def buoyancy(e)
        w = @engine.gear.enabled? && e.respond_to?(:gear_state) ? @engine.gear.carried(e)[0].to_f : 0.0
        policy("buoyancy").to_f + outfit(e).buoyancy - (w * policy("weight_sinks").to_f)
      end
    end
  end
end
