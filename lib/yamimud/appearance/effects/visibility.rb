# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Observer visibility: the one resolver every output path asks.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- who sees what ----------------------------------------------------------------------------

      # [[active, how]] for `observer` looking at `e` (a wearer): how is
      # :full, :vague (only its vague text), :covered (its covered text),
      # or :sound (heard). Perception first (light, distance, blindness,
      # invisibility, hiding), then coverage, senses, hearing, ownership.
      def visible_effects(e, observer, level: nil)
        return [] unless effects_on?

        list = wearer_effects(e)
        return [] if list.empty?

        me = observer.nil? || observer.equal?(e)
        # (an owner knows their mount's, companion's or vehicle's hidden and
        # owner-only effects too, but sees it as anyone where it is)
        own = me || owns?(observer, e)
        level ||= me ? :full : perception(observer, e)
        cov = Gear.holder?(e) ? cached_coverage(e) : nil
        by_item = cov ? cov.items.to_h { |w| [w.item, w] } : {}
        near = observer.nil? || same_place?(observer, e)
        selfish = list.any? { |a| a.item.nil? }
        # (someone taken in by a disguise doesn't see the effects that would
        # give the person away: their own, not their equipment's)
        fooled = selfish && !me && policy("disguise_hides_effects") != false && (e.is_a?(Actor) || e.is_a?(Vehicle)) &&
                 !persona_for(observer, e).instance.nil?
        states = fx_uses[:states] && (e.is_a?(Actor) || e.is_a?(Vehicle)) && list.any? { |a| state_bound?(a.defn) } ? entity_states(e) : nil
        list.filter_map do |a|
          if states && state_bound?(a.defn) # (only what suits what it is doing: flaming hooves at a gallop, spectral wings in flight)
            next unless states_ok?(a.defn, states)

            ts = text_state(a.defn, states)
            a = a.dup.tap { |x| x.state = ts } if ts
          end
          how = effect_seen(a, observer, owner: own, level: level, worn: a.item && (by_item[a.item] || :missing), cov: cov, near: near,
                                         fooled: fooled, holder: e)
          how ? [a, how] : nil
        end
      end

      def state_bound?(d) = !(d["states"].nil? && d["not_states"].nil? && d["state_text"].nil?)

      # The one rule for whether, and how, `observer` perceives an effect
      # (0.24.1: every output path asks it). nil, :full, :vague (its vague
      # text), :covered (its covered text) or :sound (its sound text).
      #
      #   owner  the observer carries it (or it is their own wearer effect):
      #          they know their hidden and owner-only effects and what is
      #          under their own clothes; senses still apply
      #   level  perception of the wearer, or of the item where it lies
      #   worn   its Coverage::Worn entry when worn (nil: carried or loose)
      #   near   in the same room (for sounds)
      #
      # Visibility comes from the effect, else its category, else
      # "transparent" for items and "projected" for wearers.
      #   fooled  taken in by the entity's disguise: its own (identifying)
      #           effects don't show
      #
      # An entity effect on an attachment point also follows what covers
      # that point (when_covered: follow its visibility, hide, text, show).
      def effect_seen(a, observer, owner:, level:, worn: nil, cov: nil, near: true, fooled: false, holder: nil)
        d = a.defn
        vis = effect_visibility(d, a.item)
        return nil if (a.hidden || vis == "owner") && !owner
        return :full if observer.nil?
        return nil if vis == "observer" && !owner && !cond_met?(d["observers"], nil, nil, observer, {})
        return nil if fooled && a.item.nil? && d["identifying"] != false

        if vis == "audible"
          return nil if observer.flag?("deaf") || !near # (heard: in the dark too, not from afar)

          return :sound
        end
        return nil if level == :none
        return nil if vis == "senses" && (Array(d["senses"]) & senses_of(observer)).empty?
        # (1.0.0) What full sight would allow comes first: poor light can
        # only make an effect vaguer, never show what coverage, concealment
        # or the equipment rule hides (an effect on a covered item, or a
        # rank mark whose gear is out of sight, has no vague glimpse either).
        seen = seen_in_full_light(a, d, vis, owner: owner, worn: worn, cov: cov, holder: holder)
        return seen unless seen && level == :vague

        d["vague"] ? :vague : nil
      end

      def seen_in_full_light(a, d, vis, owner:, worn:, cov:, holder:)
        return equipment_seen(a, holder, cov) if vis == "equipment" && a.item.nil? && !owner
        return part_seen(a, vis, cov) if a.item.nil? && a.part && cov && !owner
        return :full if owner || vis == "projected" || vis == "senses" || vis == "owner" || vis == "observer" || a.item.nil? || worn.nil?
        return nil if worn == :missing # (worn, but not among what shows)

        case vis
        when "exposed" then worn.visible && !covered_by_any?(worn, cov) ? :full : nil
        when "opaque" then worn.visible ? :full : (d["covered"] ? :covered : nil)
        else worn.visible ? :full : nil # transparent
        end
      end

      # (1.0.0) An entity effect borne by equipment: seen while the
      # equipment behind it is. For an equipment rank's effect, while what
      # the observer can see of the counted items reaches the rank that
      # brings it (seen_ranks: covered or concealed pieces count for
      # nothing); for any other source, while anything worn can be seen.
      # A projected aura is not this: it shows past clothes and cloaks.
      def equipment_seen(a, holder, cov)
        return nil unless holder && cov

        prefix = Gear::Ranks::MOD_PREFIX
        tracks = Array(a.sources).filter_map { |s| s.to_s.delete_prefix(prefix) if s.to_s.start_with?(prefix) }
        return cov.items.any?(&:visible) ? :full : nil if tracks.empty?

        seen_ranks(holder, cov).any? { |t, s| s["full"] && tracks.include?(t.id) } ? :full : nil
      end

      # An entity effect on a point of the body or the machine, seen past
      # what covers that point.
      def part_seen(a, vis, cov)
        d = a.defn
        part = a.part
        opaque = cov.covered.include?(part)
        any = opaque || cov.items.any? { |w| !w.hand && w.covers.include?(part) }
        case d["when_covered"] || "follow"
        when "show" then :full
        when "hide" then any ? nil : :full
        when "text" then any ? (d["concealed"] ? :concealed : nil) : :full
        else
          case vis
          when "exposed" then any ? nil : :full
          when "transparent" then opaque ? nil : :full
          when "opaque" then opaque ? (d["covered"] ? :covered : nil) : :full
          else :full # (projected, senses, observer: past clothes)
          end
        end
      end

      def effect_visibility(d, item = nil)
        d["visibility"] || @defs.effect_category(d["category"])&.[]("visibility") || (item.nil? && Effects.entity_scope?(d) ? "projected" : "transparent")
      end

      def same_place?(observer, e)
        r = observer.respond_to?(:room) ? observer.room : nil
        return e.room.nil? if r.nil? # (both outside the world: a Studio preview)

        r.equal?(e.room)
      end

      # [[active, how]] for an item on its own (looked at, listed on the
      # floor, in an inventory, in equipment), through the same rule. Worn
      # by someone else: as part of them. Carried, not worn, by someone
      # else: not seen. Anywhere else: as the item itself is perceived.
      def visible_item_effects(item, observer)
        return [] unless effects_on?

        holder = @engine.gear.enabled? ? @engine.gear.carrier_of(item) : nil
        owner = observer.nil? || (holder && holder.equal?(observer))
        if holder && !owner
          return [] unless Gear::ItemData.worn?(item)

          return visible_effects(holder, observer).select { |x, _| x.item.equal?(item) }
        end
        level = observer.nil? || owner ? :full : perception(observer, item) # (their own things: as their own description)
        near = observer.nil? || same_place?(observer, item)
        item_effects(item).filter_map do |a|
          how = effect_seen(a, observer, owner: owner, level: level, near: near)
          how ? [a, how] : nil
        end
      end

      # What the owner knows of their own item's effects, for managing them
      # (the effects command, their own Char.Equipment): everything but what
      # needs a sense they don't have.
      def known_item_effects(item, owner) = item_effects(item).select { |a| sensed?(a.defn, owner, a.item) }

      # Whether an observer has what an effect needs to be perceived at
      # all (only "senses" effects need anything).
      def sensed?(d, observer, item = nil)
        effect_visibility(d, item) != "senses" || !(Array(d["senses"]) & senses_of(observer)).empty?
      end

      # Under any other layer at all, clear or not (exposed effects need
      # the item uncovered).
      def covered_by_any?(w, cov)
        return false if w.hand

        cov.items.any? { |o| !o.equal?(w) && !o.hand && o.layer > w.layer && !(w.covers & o.covers).empty? }
      end
    end
  end
end
