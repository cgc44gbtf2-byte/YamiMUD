# frozen_string_literal: true

module YamiMUD
  module Companions
    # Companion.* GMCP (mixed into Companions::System), to the owner only:
    #
    #   Companion.List         every companion: id, name, template, status, level, bond
    #   Companion.Status       active companions: mode, following, health %, room, needs, sync
    #   Companion.Stats        effective statistics
    #   Companion.Resources    resource rows
    #   Companion.Abilities    known abilities, mastery, slots
    #   Companion.Equipment    worn items by slot
    #   Companion.Bond         bond, milestones reached, the next one
    #   Companion.Progression  level, experience, next level, rebirths, ascension, evolutions
    #   Companion.Appearance   how the owner sees it
    #
    # Changes mark the owner; one flush per `protocol_interval` sends only
    # the packages whose content changed (nothing for idle companions).
    module Protocol
      PACKAGES = %w[List Status Stats Resources Abilities Equipment Bond Progression Appearance].freeze

      def start_protocol
        @protocol_dirty = {}
        @protocol_sent = {}
        @protocol_task = nil
      end

      def register_gmcp
        PACKAGES.each { |n| @engine.register_gmcp_package("Companion.#{n}", owner: :companions) { active? } }
      end

      def protocol_dirty(owner)
        return unless owner && @protocol_dirty && owner.respond_to?(:session) && owner.session

        @protocol_dirty[owner.id] = owner
        @protocol_task ||= @engine.scheduler.after(policy("protocol_interval").to_f, owner: :companions, name: "companion.protocol") { flush_protocol }
      end

      def flush_protocol
        @protocol_task = nil
        list = @protocol_dirty.values
        @protocol_dirty.clear
        list.each { |o| send_protocol(o) }
      end

      def send_protocol(owner, force: false)
        s = owner.respond_to?(:session) && owner.session or return
        sent = (@protocol_sent[owner.id] ||= {})
        payloads(owner).each do |pkg, data|
          sig = data.hash
          next if !force && sent[pkg] == sig

          sent[pkg] = sig
          s.gmcp("Companion.#{pkg}", data)
          @stats[:gmcp] += 1
        end
        @protocol_sent.delete(owner.id) if @protocol_sent.size > 5000
      end

      def payloads(owner)
        all = companions_of(owner)
        act = all.select { |c| status(c) == "active" }
        {
          "List" => { "companions" => all.map { |c| list_row(c) } },
          "Status" => { "companions" => act.map { |c| status_row(c, owner) } },
          "Stats" => { "companions" => act.map { |c| { "id" => c.id, "stats" => stats_row(c) } } },
          "Resources" => { "companions" => act.map { |c| { "id" => c.id, "resources" => resources_row(c) } } },
          "Abilities" => { "companions" => act.map { |c| abilities_row(c) } },
          "Equipment" => { "companions" => act.map { |c| equipment_row(c) } },
          "Bond" => { "companions" => all.map { |c| bond_row(c) } },
          "Progression" => { "companions" => all.map { |c| progression_row(c) } },
          "Appearance" => { "companions" => act.map { |c| appearance_row(c, owner) } }
        }
      end

      def list_row(c)
        { "id" => c.id, "name" => c.name, "template" => cd(c)["t"], "category" => template_of(c)&.[]("category"),
          "status" => status(c), "level" => level(c), "bond" => bond(c).round(1), "temporary" => temporary?(c) }
      end

      def status_row(c, owner)
        { "id" => c.id, "mode" => mode(c), "following" => cd(c)["f"] == true, "health" => health_pct(c).round,
          "here" => c.room.equal?(owner.room), "room" => c.room&.name, "needs" => needs(c), "synchronized" => synced?(c),
          "fighting" => combat.enabled? && combat.engaged?(c), "expires" => cd(c).dig("tmp", "until") }.compact
      end

      def stats_row(c)
        return {} unless rpg.enabled? && rpg.block(c)

        rpg.defs.stats.keys.select { |s| shown_stat?(c, s) }.to_h { |s| [s, rpg.value(c, s).to_f.round(2)] }
      end

      def resources_row(c)
        (rpg.enabled? && rpg.resource_sheet(c) || []).map { |r| r.slice("id", "name", "value", "max") }
      end

      # The statistics a companion is described by: its template's, else
      # those that are not another profile's own (a vehicle's).
      def shown_stat?(c, stat)
        named = template_of(c)&.[]("stats")
        return named.key?(stat.to_s) if named && !named.empty?

        rpg.block(c)&.base(stat.to_s).to_f != 0.0
      end

      def abilities_row(c)
        { "id" => c.id, "slots" => slots_max(c), "used" => slots_used(c),
          "abilities" => abilities(c).map { |a| { "id" => a.id, "name" => a.name, "kind" => a["kind"] || "active", "uses" => cd(c)["mu"]&.[](a.id).to_i } } }
      end

      def equipment_row(c)
        worn = gear.enabled? ? gear.worn_items(c).map { |i, keys| { "item" => i.name, "slots" => Array(keys) } } : []
        { "id" => c.id, "worn" => worn, "carried" => c.items.count { |i| !worn.any? { |w| w["item"] == i.name } } }
      end

      def bond_row(c)
        nxt = next_milestone(c)
        { "id" => c.id, "bond" => bond(c).round(2), "max" => bond_max(c), "milestones" => Array(cd(c)["bm"]),
          "next" => nxt && { "at" => nxt[0].to_f, "name" => nxt[1]["name"] } }.compact
      end

      def progression_row(c)
        { "id" => c.id, "level" => level(c), "max" => level_cap(c), "xp" => cd(c)["xp"].to_f.round(1),
          "next" => (level(c) < level_cap(c) ? xp_needed(c).round(1) : nil), "rebirths" => cd(c)["rb"].to_i,
          "ascension" => cd(c)["as"].to_i, "evolutions" => Array(cd(c)["ev"]), "generation" => cd(c)["gen"].to_i }.compact
      end

      def appearance_row(c, owner)
        app = @engine.appearance
        short = app.respond_to?(:short) && app.active? ? YamiMUD.best_effort("companions: short") { app.short(c, owner) } : nil
        { "id" => c.id, "short" => (short || c.name).to_s.gsub(/\{.\}/, ""), "stage" => c["stage"] }.compact
      end
    end
  end
end
