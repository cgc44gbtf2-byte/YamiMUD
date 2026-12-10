# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Changes to how someone looks (mixed into Appearance::System):
    # haircuts, dye, tattoos, scars, piercings, ageing, prosthetics,
    # cybernetics, magical alteration, corruption. A modification
    # definition says what changes, for how long, what it needs, who may do
    # it and what it costs; anything can apply one: an NPC service, an item,
    # a quest, crafting, an ability, the environment, staff
    # (Appearance::System#modify, the API content packs call).
    #
    # Paid modifications are one economy unit: the money and the change
    # happen together or not at all, and the events wait for it.
    module Modifications
      # Applies modification `id` to `target`.
      #   choice:  the value chosen for its "choose" attribute
      #   payer:   who pays its cost (nil: free, e.g. a quest reward)
      #   provider: an NPC (its business or shop takes the money, if any)
      #   source:  "service", "item", "quest", "craft", "ability",
      #            "environment", "admin", "self" (checked against its sources)
      #   role:    the acting account's role (for its permission)
      def modify(target, id, choice: nil, payer: nil, provider: nil, source: "service", role: nil, by: nil, mark_part: nil)
        d = @defs.modification(id) || @defs.find(:modification, id) or raise ValidationError, "There is no such change."
        unless Array(d["sources"]).empty? || d["sources"].include?(source.to_s) || source.to_s == "admin"
          raise ValidationError, "#{d.name} can't be done that way."
        end
        if role && !Permissions.allowed?(role, d["permission"] || "play")
          raise ValidationError, "You aren't allowed to do that."
        end
        if source.to_s != "admin"
          ok, why = Gear::Conditions.check(@engine, target, d["requires"])
          raise ValidationError, "That can't be done: it needs #{why}." unless ok
        end
        tmpl = base_template(target) or raise ValidationError, "There is no appearance template for this."
        set = (d["set"] || {}).dup
        if (aid = d["choose"])
          raise ValidationError, "Choose what you'd like (#{choices_for(d, tmpl).join(', ')})." if choice.nil? || choice.to_s.strip.empty?

          spec = tmpl["attrs"][aid] or raise ValidationError, "#{d.name} doesn't apply here."
          value = coerce(spec, aid, choice)
          allowed = Array(d["choices"]).map(&:to_s)
          raise ValidationError, "That isn't on offer (#{allowed.join(', ')})." unless allowed.empty? || allowed.map(&:downcase).include?(value.to_s.downcase)

          set[aid] = value
        end
        clean = set.empty? ? {} : validate!(target, set, tmpl)
        mark = nil
        if (m = d["add_mark"])
          spec = tmpl["attrs"][m["attribute"]] or raise ValidationError, "#{d.name} doesn't apply here."
          text = choice && !d["choose"] ? choice.to_s : m["text"]
          mark = coerce(spec, m["attribute"], [{ "text" => text, "part" => mark_part || m["part"] }]).first
          have = Array(base_attrs(target, tmpl)[m["attribute"]])
          raise ValidationError, "There is no room for more." if have.size >= (spec["max_marks"] || 10).to_i
        end
        cost = d["cost"]
        run = lambda do
          if cost && cost["amount"].to_f.positive? && payer
            eco = @engine.economy
            to = provider_account(provider)
            eco.charge(payer, cost["currency"], cost["amount"].to_i, to: to, sink: "appearance_service",
                                                                         meta: { "service" => d.id, "for" => target.name })
          end
          apply_modification(target, d, clean, mark, by: by || payer)
        end
        if cost && payer
          @engine.economy.atomic { run.call }
        else
          run.call
        end
        tell(target, Grammar.fill(d["message"], look(target).pronoun)) if d["message"]
        if d["room_message"] && target.room
          target.room.broadcast(Grammar.fill(d["room_message"].gsub("$n", ref(target)), look(target).pronoun), except: target)
        end
        d.id
      end

      def choices_for(d, tmpl)
        list = Array(d["choices"]).map(&:to_s)
        return list unless list.empty?

        spec = tmpl["attrs"][d["choose"]] or return []
        Array(spec["options"]).map { |o| o["label"] || o["value"] }
      end

      # Where the money goes: the ledger account the provider names in its
      # "appearance_account" property (a business's account, say), else
      # nowhere (spent: the sink "appearance_service").
      def provider_account(provider)
        acct = provider && provider["appearance_account"]
        acct && @engine.economy.ledger.exist?(acct.to_s) ? acct.to_s : nil
      end

      def apply_modification(target, d, set, mark, by: nil)
        permanent = d["permanent"] != false && d["duration"].nil?
        removed = d["remove_mark"]
        change(target, event: :appearance_changed, modification: d.id, by: by) do |data|
          if permanent
            a = (data["a"] ||= {})
            set.each { |k, v| v.nil? ? a.delete(k) : a[k] = v }
            if mark
              list = Array(a[d["add_mark"]["attribute"]] || base_attrs(target)[d["add_mark"]["attribute"]]).dup
              a[d["add_mark"]["attribute"]] = list + [mark]
            end
            a[removed] = Array(a[removed] || base_attrs(target)[removed])[0..-2] if removed
            (data["f"] ||= {}).merge!(d["features"]) if d["features"]
            data.delete("f") if data["f"] && data["f"].empty?
          else
            until_t = (wall_now + d["duration"].to_f).round(1)
            entry = { "id" => "m#{(@seq += 1).to_s(36)}", "mod" => d.id, "until" => until_t }
            entry["a"] = set unless set.empty?
            entry["f"] = d["features"] if d["features"]
            (data["mods"] ||= []) << entry
          end
        end
        schedule_expiry(target, wall_now + d["duration"].to_f) unless permanent
        (d["features"] || {}).each { |part, f| emit(:body_feature_changed, entity: target, part: part, feature: f, by: by) }
        transform(target, d["transformation"], by: by, source: "modification:#{d.id}") if d["transformation"]
      end

      # NPCs offering modifications: their prototype's appearance
      # "services" (modification ids), here and now.
      def services_here(actor)
        room = actor.room or return []
        room.actors.flat_map do |npc|
          next [] unless npc.is_a?(Mobile)

          Array(proto_look(npc)["services"] || npc["appearance_services"]).filter_map do |sid|
            (d = @defs.modification(sid)) && [npc, d]
          end
        end
      end
    end
  end
end
