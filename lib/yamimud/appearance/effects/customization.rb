# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Cosmetic customization, unlocks, hiding and display preferences.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- unlocks and customization ---------------------------------------------------------------------

      # Whether an actor owns an entity's appearance (0.25.0): themselves,
      # a vehicle or mount they own, an entity whose "owner",
      # "companion_of", "master" or "bonded_to" prop names them, or what a
      # pack's effect_owner hook says.
      OWNER_PROPS = %w[owner companion_of master bonded_to].freeze

      def owns?(actor, e)
        return false unless actor && e
        return true if actor.equal?(e)
        # 1.0.0: the shared answer (YamiMUD::Ownership): companions, vehicles, bound items
        return true if Ownership.owned_by?(@engine, e, actor)
        # someone else's companion or vehicle is never yours, whatever its props say
        return false if Ownership.own_claim(@engine, e)

        return true if e.respond_to?(:[]) && OWNER_PROPS.any? { |k| e[k].to_s == actor.id.to_s }

        Array(@defs.hooks.fetch(:effect_owners, [])).any? { |blk| YamiMUD.best_effort("effects: owner hook") { blk.call(e, actor, @engine.api) } }
      end

      def fx_unlocked?(e, id) = e.appearance_data? && Array(e.appearance_data.dig("fx", "unlocked")).include?(id.to_s)

      def unlock_effect(e, id, source: "admin", by: nil)
        d = effect!(id)
        return d if fx_unlocked?(e, d.id)

        max = policy("max_unlocked").to_i
        change(e, event: :equipment_effect_unlocked, effect: d.id, source: source.to_s, by: by) do |data|
          list = ((data["fx"] ||= {})["unlocked"] ||= [])
          raise ValidationError, "You can't keep more than #{max} cosmetics." if max.positive? && list.size >= max

          list << d.id
        end
        tell(e, "{cyan}You can now use #{d.name}.{x}")
        d
      end

      # Buys an unlockable effect from an NPC who offers it (unlock.npcs),
      # the fee through the economy (to the NPC's shop, else out of it).
      def buy_effect(actor, id)
        d = effect!(id)
        u = d["unlock"] or raise ValidationError, "#{d.name} isn't offered by anyone."
        raise ValidationError, "You already have #{d.name}." if fx_unlocked?(actor, d.id)

        npc = actor.room&.contents&.find { |x| x.is_a?(Mobile) && Array(u["npcs"]).include?(x.proto_id) }
        raise ValidationError, "Nobody here offers #{d.name}." unless npc

        eco = @engine.economy
        eco.atomic do
          shop = @engine.gear.enabled? ? @engine.gear.shop_of(npc) : nil
          (u["fee"] || {}).each do |cur, n|
            eco.charge(actor, cur, Gear::Formula.eval(n, {}).ceil, to: shop ? eco.merchant_account(shop) : nil, sink: "cosmetics",
                                                                    meta: { "effect" => d.id })
          end
          unlock_effect(actor, d.id, source: "service:#{npc.proto_id}")
        end
        d
      end

      # A consumable whose appearance "unlocks" lists effects: used up, they
      # are unlocked.
      def learn_from_item(actor, item)
        ids = Array(item_look(item)["unlocks"])
        raise ValidationError, "#{item.name} teaches no cosmetic." if ids.empty?
        raise ValidationError, "You aren't carrying #{item.name}." unless @engine.gear.carrier_of(item).equal?(actor)

        out = []
        @engine.economy.atomic do
          @engine.economy.set_aside(item, 1)
          ids.each { |id| out << unlock_effect(actor, id, source: "item:#{item.proto_id}") }
        end
        out
      end

      # A player puts an unlocked cosmetic on an item they carry.
      def select_effect(actor, item, id)
        d = effect!(id)
        raise ValidationError, "You haven't unlocked #{d.name}." unless fx_unlocked?(actor, d.id)
        raise ValidationError, "You aren't carrying #{item.name}." unless @engine.gear.carrier_of(item).equal?(actor)

        v = @engine.gear.gear?(item) ? @engine.gear.view(item) : nil
        raise ValidationError, "#{d.name} doesn't suit #{item.name}." if d["applies"] && (v.nil? || (Array(d["applies"]) & v.categories).empty?)

        item = @engine.gear.split_for_advance(item) if Gear::ItemData.qty(item) > 1 # (one unlock decorates one item, not a stack)
        change_item_fx(item, event: :equipment_effect_applied, effect: d.id, by: actor.name, source: "selected") do |fx|
          fx["add"] = Array(fx["add"]) | [d.id]
          fx["off"] = Array(fx["off"]) - [d.id]
        end
        d
      end

      # An unlocked cosmetic put on an entity the actor owns (0.25.0):
      # themselves, their mount, companion or vehicle. Unlocked by the
      # actor, or by the entity itself (a companion's own evolution).
      def select_entity_effect(actor, target, id)
        d = effect!(id)
        raise ValidationError, "That isn't yours to change." unless owns?(actor, target)
        raise ValidationError, "You haven't unlocked #{d.name}." unless fx_unlocked?(actor, d.id) || fx_unlocked?(target, d.id)
        raise ValidationError, "#{d.name} is an item's effect." unless Effects.entity_scope?(d)

        apply_entity_effect(target, d.id, by: actor.name, source: "selected")
      end

      # Colours, a style or a description of the player's own, within the
      # effect's customize rules; a fee through the economy.
      # `item` is an item the actor carries, or (0.25.0) an entity whose
      # appearance they own: themselves, their mount, companion or vehicle.
      def customize_effect(actor, item, id, colors: nil, style: nil, text: nil, intensity: nil, attach: nil, reset: false)
        raise ValidationError, "Effects can't be customized in this game." unless policy("customization")

        d = effect!(id)
        c = d["customize"] or raise ValidationError, "#{d.name} can't be customized."
        if item.is_a?(Item)
          raise ValidationError, "You aren't carrying #{item.name}." unless @engine.gear.carrier_of(item).equal?(actor)
          raise ValidationError, "#{item.name} doesn't show #{d.name}." unless item_effects(item).any? { |a| a.id == d.id }
        else
          raise ValidationError, "That isn't yours to change." unless owns?(actor, item)
          raise ValidationError, "#{d.name} isn't on #{actor.equal?(item) ? 'you' : item.name}." unless wearer_effects(item).any? { |a| !a.item && a.id == d.id }
        end

        change = {}
        unless reset
          if colors
            allowed = c["colors"] == true ? (policy("palette") || {}).keys + Array(d["colors"]) : Array(c["colors"])
            colors = Array(colors).map { |x| x.to_s.downcase.strip }.first(2)
            bad = colors - allowed
            raise ValidationError, "#{d.name} can be #{Grammar.list(allowed, conj: 'or')}." unless bad.empty? && !allowed.empty?

            change["colors"] = colors
          end
          if style
            raise ValidationError, "#{d.name} has no style #{style}." unless c["styles"] && (d["styles"] || {}).key?(style.to_s)

            change["style"] = style.to_s
          end
          if text
            raise ValidationError, "#{d.name}'s description can't be written by players." unless c["text"]

            change["text"] = clean_custom_text(text)
          end
          unless intensity.nil?
            raise ValidationError, "#{d.name}'s intensity can't be changed." unless c["intensity"]

            lo, hi = c["intensity"].is_a?(Array) ? c["intensity"].map(&:to_i) : [1, 10]
            n = intensity.to_i
            raise ValidationError, "#{d.name}'s intensity goes from #{lo} to #{hi}." unless n.between?(lo, hi)

            change["intensity"] = n
          end
          unless attach.nil?
            spots = c["attach"].is_a?(Array) ? c["attach"].map(&:to_s) : []
            raise ValidationError, "#{d.name} can be moved to #{Grammar.list(spots, conj: 'or')}." unless spots.include?(attach.to_s)
            raise ValidationError, "#{d.name} goes on a body, not an item." if item.is_a?(Item)

            pts = attachment_points(item)
            raise ValidationError, "There is no #{attach.to_s.tr('_', ' ')} there for it." unless pts.empty? || pts[attach.to_s]

            change["attach"] = [attach.to_s]
          end
          raise ValidationError, "Change its colours, style, text, intensity or place." if change.empty?
        end
        eco = @engine.economy
        unless item.is_a?(Item)
          eco.atomic do
            (c["fee"] || {}).each { |cur, n| eco.charge(actor, cur, Gear::Formula.eval(n, {}).ceil, sink: "cosmetics", meta: { "effect" => d.id }) }
            change(item, event: :equipment_effect_customized, effect: d.id, by: actor.name, change: change) do |data|
              cu = ((data["fx"] ||= {})["custom"] ||= {})
              reset ? cu.delete(d.id) : cu[d.id] = (cu[d.id] || {}).merge(change)
              data["fx"].delete("custom") if cu.empty?
            end
          end
          return d
        end
        eco.atomic do
          (c["fee"] || {}).each { |cur, n| eco.charge(actor, cur, Gear::Formula.eval(n, {}).ceil, sink: "cosmetics", meta: { "effect" => d.id }) }
          # (one item of a stack is customized: the rest keep their look;
          # the split is undone with the unit)
          item = @engine.gear.split_for_advance(item) if Gear::ItemData.qty(item) > 1
          change_item_fx(item, event: :equipment_effect_customized, effect: d.id, by: actor.name, change: change) do |fx|
            cu = (fx["custom"] ||= {})
            reset ? cu.delete(d.id) : cu[d.id] = (cu[d.id] || {}).merge(change)
          end
        end
        d
      end

      # A player's words in an effect: one line, no colour codes, links,
      # control characters or person references; pronoun and colour tokens
      # stay ({his}, {color}).
      def clean_custom_text(text)
        max = policy("custom_text_max").to_i
        raise ValidationError, "Players can't write effect descriptions here." if max.zero?

        t = text.to_s.gsub(/\e\[[0-9;?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e./, "") # (terminal sequences, whole)
        t = t.gsub(/\uE000[^\uE001]*\uE001/, "") # (person references, whole)
        t = ANSI.clean_input(t).gsub(/[#{MARK_CHARS}]/o, "").gsub(/\{(?!(?:he|him|his|He|His|color|color2|Color|item)\})[^}]*\}?/, "").strip
        raise ValidationError, "At most #{max} characters." if t.length > max
        raise ValidationError, "Say what it looks like." if t.empty?

        t
      end

      # Players hide (and show again) suppressible effects of their own
      # items, or their own wearer effects; and choose how effects are shown
      # to them.
      def set_hidden(actor, id, hidden, item: nil)
        d = effect!(id)
        raise ValidationError, "#{d.name} can't be hidden." if d["suppressible"] == false

        if item.is_a?(Item)
          raise ValidationError, "You aren't carrying #{item.name}." unless @engine.gear.carrier_of(item).equal?(actor)

          change_item_fx(item) { |fx| fx["hidden"] = hidden ? Array(fx["hidden"]) | [d.id] : Array(fx["hidden"]) - [d.id] }
        else
          target = item || actor # (0.25.0: their mount, companion or vehicle too)
          raise ValidationError, "That isn't yours to change." unless owns?(actor, target)

          change(target, quiet: true) do |data|
            fx = (data["fx"] ||= {})
            fx["hidden"] = hidden ? Array(fx["hidden"]) | [d.id] : Array(fx["hidden"]) - [d.id]
          end
        end
        d
      end

      def set_fx_mode(actor, mode)
        raise ValidationError, "Modes: #{EFFECT_MODES.join(', ')}." unless EFFECT_MODES.include?(mode.to_s)

        change(actor, quiet: true) { |data| (data["fx"] ||= {})["mode"] = mode.to_s }
        @cache.clear # (descriptions cached for this observer)
        mode.to_s
      end

      # Why an effect is or isn't on an item (for `effects inspect` and the
      # Studio): [active?, reasons].
      def effect_reasons(item, d)
        holder = @engine.gear.carrier_of(item)
        view = @engine.gear.gear?(item) ? @engine.gear.view(item) : nil
        why = []
        why << "not on this item (no prototype, item, automatic or score source)" unless proto_effects(item).any? { |e| (e.is_a?(Hash) ? e["id"] : e).to_s == d.id } ||
                                                                                          Array(item_fx(item)["add"]).include?(d.id) || d["auto"]
        why << "for #{Array(d['applies']).join(', ')}" if d["applies"] && view && (Array(d["applies"]) & view.categories).empty?
        why << "its conditions aren't met" if d["when"] && !cond_met?(d["when"], item, view, holder, {})
        why << "switched off by its off conditions" if d["off_when"] && cond_met?(d["off_when"], item, view, holder, {})
        active = item_effects(item).any? { |a| a.id == d.id }
        why << "outranked (priority, group or replacement)" if why.empty? && !active
        [active, why]
      end

      # Why an entity effect is or isn't on an entity (staff test, Studio).
      def entity_effect_reasons(e, d)
        why = []
        why << "it's an item's effect" unless Effects.entity_scope?(d)
        why << "not for #{entity_roles(e).join('/')} (for #{Array(d['entities']).join(', ')})" unless eligible?(d, e)
        why << "its conditions aren't met" if d["when"] && !cond_met?(d["when"], nil, nil, e, {})
        why << "switched off by its off conditions" if d["off_when"] && cond_met?(d["off_when"], nil, nil, e, {})
        if d["attach"]
          _, st = resolve_attach(d, e, attachment_points(e), nil)
          why << "no #{Array(d['attach']).join(' or ')} to show on" if st == :missing
        end
        active = wearer_effects(e).any? { |a| !a.item && a.id == d.id }
        why << "no source gives it (automatic, prototype, species, transformation, score or its own)" if why.empty? && !active
        [active, why]
      end
    end
  end
end
