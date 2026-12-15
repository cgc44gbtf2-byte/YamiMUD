# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Factions as organisations (mixed into Warfare::System).
    #
    # A faction is the territory system's controller "faction:<id>": what
    # it holds, the territory system decides; who belongs to it, this
    # module does (Territory::Relations asks). Three origins:
    #   content   declared by a pack or a record (war_faction); NPCs belong
    #             through their prototype's "faction" field, players may
    #             join if its type or its own settings allow (hybrid)
    #   player    founded by a player (war_policy player_factions)
    # Ranks have a level and permissions (PERMISSIONS); nobody may give a
    # rank, or a permission, at or above their own level or that they don't
    # hold themselves: permissions never escalate.
    module Organizations
      def factions = @factions.values.reject { |f| f["dissolved"] }
      def faction(id) = id && (f = @factions[id.to_s]) && !f["dissolved"] ? f : nil

      def find_faction(word)
        w = word.to_s.downcase.strip.delete_prefix("faction:")
        return nil if w.empty?

        faction(w) || faction(w.tr(' ', '_')) || factions.find { |f| f["name"].downcase == w } ||
          factions.find { |f| f["id"].start_with?(w) || f["name"].downcase.start_with?(w) }
      end

      def faction!(word) = find_faction(word) || raise(ValidationError, "There is no faction called #{word}.")
      def faction_name(id) = faction(id)&.[]("name") || id.to_s.tr('_', ' ').capitalize
      def factions_of(c) = c ? @member_idx[c.respond_to?(:id) ? c.id : c.to_s].select { |id| faction(id) } : []
      def member_of?(c, fid) = c.is_a?(Character) && !!faction(fid)&.dig("members", c.id)
      def managed?(fid) = !faction(fid).nil?
      def membership(c, f) = c.is_a?(Character) ? f.dig("members", c.id) : nil
      def ranks_of(f) = f["ranks"] || Warfare.ranks!(DEFAULT_RANKS)
      def rank_def(f, rid) = ranks_of(f).find { |r| r["id"] == rid.to_s }
      def lowest_rank(f) = ranks_of(f).min_by { |r| r["level"] }
      def leader_rank(f) = ranks_of(f).max_by { |r| r["level"] }
      def level_of(c, f) = (m = membership(c, f)) ? rank_def(f, m["rank"])&.[]("level").to_i : -1

      # The faction a character acts for in warfare (the first, or the one named).
      def primary_faction(c, word = nil)
        list = factions_of(c)
        return faction!(word).tap { |f| raise ValidationError, "You don't belong to #{f['name']}." unless list.include?(f["id"]) || staff?(c) } if word && !word.to_s.empty?

        list.first && faction(list.first)
      end

      def may?(c, f, perm)
        return true if staff?(c)

        m = membership(c, f) or return false
        perms = rank_def(f, m["rank"])&.[]("permissions") || []
        perms.include?("*") || perms.include?(perm.to_s)
      end

      def may!(c, f, perm)
        raise ValidationError, "Your rank in #{f['name']} may not #{perm.to_s.tr('_', ' ')}." unless may?(c, f, perm)
      end

      # -- content factions ------------------------------------------------------------------------

      # Pack- and record-declared factions exist from the start (their
      # members and state come and go with the game).
      def sync_content_factions!
        @defs.all(:faction).each_value do |d|
          f = @factions[d.id]
          if f.nil? || f["dissolved"]
            f = new_faction_doc(d.id, d.name, origin: "content", type: d["type"])
            @factions[d.id] = f
            faction_history!(f, "established", by: "content")
          end
          f["name"] = d.name
          f["npc"] = d["npc"] == true
          f["type"] = d["type"] if d["type"]
          f["ranks"] = d["ranks"] if d["ranks"]
          f["hq"] = d["hq"] if d["hq"]
          f["open"] = d["open"] unless d["open"].nil?
          f["requires"] = d["requires"] if d["requires"]
          f["max_members"] = d["max_members"] if d["max_members"]
          f["color"] = d["color"] if d["color"]
          faction_dirty!(f)
        end
        reindex_members!
      end

      def new_faction_doc(id, name, origin:, type: nil)
        t = @defs.faction_type(type)
        { "id" => id, "name" => name, "origin" => origin, "type" => type, "npc" => false, "created" => now.round,
          "members" => {}, "ranks" => t&.[]("ranks") || Warfare.ranks!(DEFAULT_RANKS), "applications" => {}, "invites" => {},
          "announcements" => [], "history" => [], "supplies" => {}, "open" => t&.[]("open") == true, "leader" => nil }
      end

      # -- founding -------------------------------------------------------------------------------

      def creatable_types = @defs.all(:faction_type).values.select { |t| t["player"] != false }

      def create_faction!(c, name, type: nil)
        active!
        raise ValidationError, "Players may not found factions in this world." unless policy("player_factions")

        name = Warfare.name!(name, "A faction's name")
        id = slug(name)
        raise ValidationError, "There is already a faction called #{name}." if @factions[id] && !@factions[id]["dissolved"]
        raise ValidationError, "That name belongs to another faction." if faction_entry_exists?(id) || find_faction(name)

        max = policy("max_factions_per_character").to_i
        raise ValidationError, "You already belong to #{max == 1 ? 'a faction' : "#{max} factions"}." if factions_of(c).size >= max

        t = type ? (@defs.find(:faction_type, type) || raise(ValidationError, "There is no kind of faction called #{type}.")) : creatable_types.first
        raise ValidationError, "Players may not found a #{t.name}." if t && t["player"] == false

        unmet = requirements_unmet(c, policy("creation_requires"), nil) + requirements_unmet(c, t&.[]("requires"), nil)
        raise ValidationError, "To found a faction: #{unmet.join('; ')}." unless unmet.empty?

        cond = hook_refusal(:conditions, c, nil, "create")
        raise ValidationError, cond if cond

        cost = t&.[]("cost") || policy("creation_cost")
        f = new_faction_doc(id, name, origin: "player", type: t&.id)
        leader = leader_rank(f)
        f["members"][c.id] = { "name" => c.name, "rank" => leader["id"], "joined" => now.round }
        f["leader"] = c.id
        f["protected_until"] = (now + (protection("new_faction_hours").to_f * 3600)).round
        op = "warfare:found:#{id}:#{c.id}:#{now.round}"
        pay!(c, cost, "war_faction_founding", op: op, meta: { "faction" => id }) if cost
        @factions[id] = f
        reindex_members!
        faction_history!(f, "founded", by: c.name, member: c.name)
        audit!(:faction_founded, by: c, faction: id, name: name)
        publish(:war_faction_created, faction: id, name: name, by: c, origin: "player")
        f
      end

      def faction_entry_exists?(id) = !YamiMUD.best_effort("warfare: faction record") { @engine.gameplay&.factions&.get(id) }.nil? && !@defs.get(:faction, id)

      def slug(name)
        base = name.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        base = "f_#{base}" unless base.match?(/\A[a-z]/)
        base[0, 36].sub(/_+\z/, "")
      end

      # -- membership ------------------------------------------------------------------------------

      def max_members(f) = (f["max_members"] || @defs.faction_type(f["type"])&.[]("max_members") || policy("max_members")).to_i

      def join_refusal(c, f)
        return "You already belong to #{f['name']}." if member_of?(c, f["id"])

        max = policy("max_factions_per_character").to_i
        return "You already belong to #{max == 1 ? 'a faction' : "#{max} factions"}." if factions_of(c).size >= max
        return "#{f['name']} is full." if f["members"].size >= max_members(f)
        return "#{f['name']} takes no players." if f["origin"] == "content" && f["npc"] && !f["open"] && !@defs.faction_type(f["type"])&.[]("player")

        unmet = requirements_unmet(c, f["requires"], f) + requirements_unmet(c, @defs.faction_type(f["type"])&.[]("requires"), f)
        return "To join #{f['name']}: #{unmet.join('; ')}." unless unmet.empty?

        hook_refusal(:conditions, c, f, "join")
      end

      # Asks to join (or joins at once, where a faction is open).
      def apply!(c, f, message = nil)
        active!
        why = join_refusal(c, f)
        raise ValidationError, why if why
        return add_member!(f, c, by: c, how: "joined") if f["open"]

        f["applications"][c.id] = { "name" => c.name, "t" => now.round, "message" => message.to_s[0, 200] }
        faction_history!(f, "applied", member: c.name)
        publish(:war_application, faction: f["id"], character: c, message: message.to_s[0, 200])
        tell_members(f, "#{c.name} asks to join #{f['name']}.", perm: "recruit")
        :applied
      end

      def invite!(by, f, target)
        may!(by, f, "invite")
        why = join_refusal(target, f)
        raise ValidationError, why if why

        f["invites"][target.id] = { "name" => target.name, "by" => by.name, "until" => (now + (policy("invite_hours").to_f * 3600)).round }
        faction_history!(f, "invited", member: target.name, by: by.name)
        publish(:war_invitation, faction: f["id"], character: target, by: by)
        tell(target, "#{by.name} invites you to join #{f['name']} ('faction accept #{f['id']}').")
        target
      end

      def accept_invite!(c, f)
        inv = f["invites"][c.id]
        raise ValidationError, "#{f['name']} hasn't invited you." unless inv && inv["until"].to_f > now

        why = join_refusal(c, f)
        raise ValidationError, why if why

        f["invites"].delete(c.id)
        add_member!(f, c, by: inv["by"], how: "invited")
      end

      def decline_invite!(c, f)
        raise ValidationError, "#{f['name']} hasn't invited you." unless f["invites"].delete(c.id)

        faction_dirty!(f)
        :declined
      end

      def approve!(by, f, cid)
        may!(by, f, "recruit")
        app = f["applications"][cid] or raise ValidationError, "There is no such application."
        target = character_by_id(cid) or raise ValidationError, "#{app['name']} can't be found."
        why = join_refusal(target, f)
        raise ValidationError, why if why

        f["applications"].delete(cid)
        add_member!(f, target, by: by.name, how: "approved")
      end

      def reject!(by, f, cid)
        may!(by, f, "recruit")
        app = f["applications"].delete(cid) or raise ValidationError, "There is no such application."
        faction_history!(f, "rejected", member: app["name"], by: by.name)
        app
      end

      def add_member!(f, c, by:, how:)
        f["members"][c.id] = { "name" => c.name, "rank" => lowest_rank(f)["id"], "joined" => now.round }
        f["leader"] ||= c.id if f["origin"] == "player"
        f["applications"].delete(c.id)
        f["invites"].delete(c.id)
        reindex_members!
        faction_history!(f, how, member: c.name, by: by.is_a?(Character) ? by.name : by)
        audit!(:member_joined, by: by.is_a?(Character) ? by : nil, faction: f["id"], member: c.id)
        publish(:war_member_joined, faction: f["id"], character: c, how: how)
        tell_members(f, "#{c.name} joins #{f['name']}.")
        refresh_protocol(c)
        f
      end

      def leave!(c, f)
        raise ValidationError, "You don't belong to #{f['name']}." unless member_of?(c, f["id"])

        remove_member!(f, c.id, by: c, how: "left")
      end

      def kick!(by, f, cid)
        may!(by, f, "kick")
        m = f["members"][cid] or raise ValidationError, "They don't belong to #{f['name']}."
        raise ValidationError, "You may only remove members of a lower rank." unless staff?(by) || rank_level(f, m["rank"]) < level_of(by, f)

        remove_member!(f, cid, by: by, how: "removed")
      end

      def remove_member!(f, cid, by:, how:)
        m = f["members"].delete(cid) or return nil
        was_leader = f["leader"] == cid
        reindex_members!
        faction_history!(f, how, member: m["name"], by: by.is_a?(Character) ? by.name : by.to_s)
        audit!(:member_left, by: by.is_a?(Character) ? by : nil, faction: f["id"], member: cid, how: how)
        publish(:war_member_left, faction: f["id"], character_id: cid, name: m["name"], how: how)
        succeed!(f) if was_leader
        refresh_protocol(online(cid))
        m
      end

      def rank_level(f, rid) = rank_def(f, rid)&.[]("level").to_i

      # Moves a member to another rank: never to one at or above your own
      # level, never someone at or above it (the leader's rank passes only
      # by succession or `faction leader`).
      def set_rank!(by, f, cid, rid)
        m = f["members"][cid] or raise ValidationError, "They don't belong to #{f['name']}."
        r = rank_def(f, rid) || ranks_of(f).find { |x| x["name"].casecmp?(rid.to_s) } or raise ValidationError, "#{f['name']} has no rank #{rid}."
        up = r["level"] > rank_level(f, m["rank"])
        may!(by, f, up ? "promote" : "demote")
        unless staff?(by)
          mine = level_of(by, f)
          raise ValidationError, "You can't change the rank of someone at or above your own." if rank_level(f, m["rank"]) >= mine
          raise ValidationError, "You can only give ranks below your own." if r["level"] >= mine
        end
        raise ValidationError, "The leader's rank passes with leadership ('faction leader')." if r["id"] == leader_rank(f)["id"] && !staff?(by)

        from = m["rank"]
        m["rank"] = r["id"]
        faction_history!(f, up ? "promoted" : "demoted", member: m["name"], from: from, to: r["id"], by: by.name)
        audit!(:rank_changed, by: by, faction: f["id"], member: cid, from: from, to: r["id"])
        publish(:war_rank_changed, faction: f["id"], character_id: cid, from: from, to: r["id"], by: by)
        m
      end

      # Defines or changes a rank (permission "ranks"): below your own level
      # and with no permission you don't hold yourself.
      def define_rank!(by, f, rid, name: nil, level: nil, permissions: nil)
        may!(by, f, "ranks")
        rid = Warfare.id!(rid, "A rank's id")
        list = Gear.deep_copy(ranks_of(f))
        r = list.find { |x| x["id"] == rid } || { "id" => rid, "name" => rid.tr('_', ' ').capitalize, "level" => 1, "permissions" => [] }
        r["name"] = name.to_s[0, 30] if name
        r["level"] = level.to_i if level
        r["permissions"] = Array(permissions).map(&:to_s) if permissions
        unless staff?(by)
          mine = level_of(by, f)
          raise ValidationError, "Ranks you define stay below your own level (#{mine})." if r["level"] >= mine
          own = rank_def(f, membership(by, f)["rank"])["permissions"]
          extra = own.include?("*") ? [] : r["permissions"] - own
          raise ValidationError, "You can't grant what you don't hold: #{extra.join(', ')}." unless extra.empty?
          raise ValidationError, "Only the leader's rank holds every permission." if r["permissions"].include?("*")
        end
        list.reject! { |x| x["id"] == rid }
        list << r
        f["ranks"] = Warfare.ranks!(list)
        faction_history!(f, "rank_defined", rank: rid, by: by.name)
        audit!(:rank_defined, by: by, faction: f["id"], rank: rid, level: r["level"], permissions: r["permissions"].join(" "))
        r
      end

      def remove_rank!(by, f, rid)
        may!(by, f, "ranks")
        r = rank_def(f, rid) or raise ValidationError, "#{f['name']} has no rank #{rid}."
        raise ValidationError, "The leader's and the lowest ranks stay." if [leader_rank(f), lowest_rank(f)].include?(r)
        raise ValidationError, "You can only remove ranks below your own." unless staff?(by) || r["level"] < level_of(by, f)

        f["members"].each_value { |m| m["rank"] = lowest_rank(f)["id"] if m["rank"] == r["id"] }
        f["ranks"] = ranks_of(f).reject { |x| x["id"] == r["id"] }
        faction_history!(f, "rank_removed", rank: r["id"], by: by.name)
        r
      end

      # -- leadership ------------------------------------------------------------------------------

      def transfer_leadership!(by, f, cid)
        raise ValidationError, "Only #{f['name']}'s leader hands on its leadership." unless f["leader"] == by.id || staff?(by)

        m = f["members"][cid] or raise ValidationError, "They don't belong to #{f['name']}."
        old = f["leader"]
        f["members"][old]["rank"] = (ranks_of(f)[1] || lowest_rank(f))["id"] if old && f["members"][old]
        m["rank"] = leader_rank(f)["id"]
        f["leader"] = cid
        faction_history!(f, "leader", member: m["name"], by: by.name)
        audit!(:leader_changed, by: by, faction: f["id"], from: old, to: cid)
        publish(:war_leader_changed, faction: f["id"], from: old, to: cid, how: "handed")
        m
      end

      # A leader gone: the highest-ranked, longest-serving member follows;
      # nobody left, a player faction dissolves.
      def succeed!(f)
        heir = f["members"].max_by { |_, m| [rank_level(f, m["rank"]), -m["joined"].to_i] }
        if heir
          old = f["leader"]
          f["leader"] = heir[0]
          heir[1]["rank"] = leader_rank(f)["id"]
          faction_history!(f, "succession", member: heir[1]["name"])
          publish(:war_leader_changed, faction: f["id"], from: old, to: heir[0], how: "succession")
          tell_members(f, "#{heir[1]['name']} now leads #{f['name']}.")
        else
          f["leader"] = nil
          dissolve!(nil, f, why: "no members left") if f["origin"] == "player"
        end
        faction_dirty!(f)
      end

      def dissolve!(by, f, why: nil)
        if by
          raise ValidationError, "Only #{f['name']}'s leader may dissolve it." unless f["leader"] == by.id || staff?(by)
          raise ValidationError, "A content faction is removed by its pack or record, not dissolved." if f["origin"] == "content" && !staff?(by)
        end
        live = wars_of(f["id"]).select { |w| live_war?(w) }
        raise ValidationError, "#{f['name']} is at war: surrender or make peace first." if by && !live.empty?

        live.each { |w| end_war!(w, outcome: "surrender", winner: other_side(w, side_of(w, f["id"])), why: "#{f['name']} dissolved") }
        territories_held(f["id"]).each do |h|
          YamiMUD.best_effort("warfare: abandon") { territories.change_state!(h, "abandoned", by: "warfare", why: "#{f['name']} dissolved", force: true) }
        end
        refund_treasury!(f, by)
        members = f["members"].keys
        f["dissolved"] = now.round
        f["members"] = {}
        @state["diplomacy"].delete_if { |k, _| k.split("|").include?(f["id"]) }
        @state["proposals"].delete_if { |_, p| [p["from"], p["to"]].include?(f["id"]) }
        reindex_members!
        faction_history!(f, "dissolved", by: by&.name, why: why)
        state_dirty!
        audit!(:faction_dissolved, by: by, faction: f["id"], why: why)
        publish(:war_faction_dissolved, faction: f["id"], by: by, why: why)
        members.each { |cid| refresh_protocol(online(cid)) }
        f
      end

      # What a dissolved faction's treasury held goes to whoever dissolved
      # it (or stays, if nobody did), in one transaction.
      def refund_treasury!(f, by)
        return unless by.is_a?(Character)

        eco = @engine.economy
        acct = treasury_account(f["id"])
        YamiMUD.best_effort("warfare: refund") do
          eco.ledger.balances(acct).each do |cur, amount|
            next unless amount.to_i.positive?

            eco.atomic { eco.pay(from: acct, to: by, cur: cur, amount: amount.to_i, type: "payment", fee: false, op: "warfare:dissolve:#{f['id']}:#{cur}", meta: { "faction" => f["id"] }) }
          end
        end
      end

      # -- headquarters, announcements, talk ----------------------------------------------------

      def set_hq!(by, f, room)
        may!(by, f, "headquarters")
        held = territories.at(room).any? { |h| h.controller == "faction:#{f['id']}" }
        raise ValidationError, "A headquarters stands in land #{f['name']} holds." unless held || staff?(by)

        f["hq"] = room.id
        faction_history!(f, "headquarters", room: room.id, by: by.name)
        room
      end

      def announce!(by, f, text)
        may!(by, f, "announce")
        text = text.to_s.strip[0, 500]
        raise ValidationError, "Announce what?" if text.empty?

        (f["announcements"] ||= []) << { "t" => now.round, "by" => by.name, "text" => text }
        f["announcements"] = f["announcements"].last(50)
        faction_dirty!(f)
        publish(:war_announcement, faction: f["id"], by: by, text: text)
        tell_members(f, "{yellow}[#{f['name']}] #{by.name} announces:{x} #{text}")
        text
      end

      def faction_say!(c, f, text)
        raise ValidationError, "You don't belong to #{f['name']}." unless member_of?(c, f["id"]) || staff?(c)

        text = text.to_s.strip[0, 400]
        raise ValidationError, "Say what?" if text.empty?

        tell_members(f, "{cyan}[#{f['name']}] #{c.name}:{x} #{text}")
        text
      end

      def tell_members(f, text, perm: nil)
        idx = online_index
        f["members"].each_key do |cid|
          c = idx[cid] or next
          next if perm && !may?(c, f, perm)

          tell(c, text)
        end
      end

      def online_members(fid)
        f = faction(fid) or return []
        idx = online_index
        f["members"].keys.filter_map { |cid| idx[cid] }.select(&:online?)
      end

      # -- treasury ------------------------------------------------------------------------------------

      def treasury_account(fid)
        eco = @engine.economy
        eco.treasury!(eco.treasury_id("war_#{fid}"))
      end

      def treasury_balance(fid, cur = nil)
        eco = @engine.economy
        cur ||= YamiMUD.best_effort("warfare: currency") { eco.default_currency(nil) }
        return 0 unless cur

        YamiMUD.best_effort("warfare: treasury") { eco.ledger.available(treasury_account(fid), cur) }.to_i
      end

      def treasury_deposit!(c, f, amount, cur = nil)
        raise ValidationError, "You don't belong to #{f['name']}." unless member_of?(c, f["id"]) || staff?(c)

        eco = @engine.economy
        cur ||= eco.default_currency(c.room)
        amount = amount.to_i
        raise ValidationError, "Pay in a whole amount." unless amount.positive?
        raise ValidationError, "You don't carry that much." if eco.carried(c, cur) < amount

        eco.atomic { eco.pay(from: c, to: treasury_account(f["id"]), cur: cur, amount: amount, type: "payment", fee: false, by: c, meta: { "for" => "war_treasury", "faction" => f["id"] }) }
        faction_history!(f, "treasury_in", member: c.name, amount: amount, currency: cur)
        publish(:war_treasury_changed, faction: f["id"], amount: amount, currency: cur, by: c)
        treasury_balance(f["id"], cur)
      end

      def treasury_withdraw!(c, f, amount, cur = nil)
        may!(c, f, "treasury")
        eco = @engine.economy
        cur ||= eco.default_currency(c.room)
        amount = amount.to_i
        raise ValidationError, "Take out a whole amount." unless amount.positive?
        raise ValidationError, "The treasury holds only #{treasury_balance(f['id'], cur)}." if treasury_balance(f["id"], cur) < amount

        eco.atomic { eco.pay(from: treasury_account(f["id"]), to: c, cur: cur, amount: amount, type: "payment", fee: false, by: c, meta: { "for" => "war_treasury", "faction" => f["id"] }) }
        faction_history!(f, "treasury_out", member: c.name, amount: amount, currency: cur)
        audit!(:treasury_out, by: c, faction: f["id"], amount: amount, currency: cur)
        publish(:war_treasury_changed, faction: f["id"], amount: -amount, currency: cur, by: c)
        treasury_balance(f["id"], cur)
      end

      # Pays a cost from a character (one economy unit, one-time op id).
      def pay!(c, cost, sink, op:, meta: {})
        amount = cost["amount"].to_f.ceil
        return 0 unless amount.positive?

        eco = @engine.economy
        cur = (cost["currency"] || eco.default_currency(c.room)).to_s
        raise ValidationError, "You need #{eco.fmt(cur, amount)}." if eco.carried(c, cur) < amount

        eco.atomic { eco.charge(c, cur, amount, sink: sink, op: op, meta: meta) }
        amount
      end

      # Pays a cost from a faction's treasury (one-time op id).
      def pay_from_treasury!(fid, cost, sink, op:, meta: {})
        amount = cost["amount"].to_f.ceil
        return 0 unless amount.positive?

        eco = @engine.economy
        cur = (cost["currency"] || eco.default_currency(nil)).to_s
        return amount if eco.ledger.op_seen?(op)

        acct = treasury_account(fid)
        raise ValidationError, "#{faction_name(fid)}'s treasury lacks #{eco.fmt(cur, amount)}." if eco.ledger.available(acct, cur) < amount

        eco.atomic { eco.destroy(from: acct, cur: cur, amount: amount, sink: sink, op: op, meta: meta) }
        amount
      end

      # -- requirements -----------------------------------------------------------------------------

      # A requirement: {standing: {faction: min}, stats: {stat: min}, role: player|builder|..., condition: hook id}.
      def requirements_unmet(c, req, f)
        return [] unless req.is_a?(Hash)

        out = []
        (req["standing"] || {}).each do |fid, min|
          out << "standing #{min} with #{faction_name(fid)}" if c.standing(fid.to_s).to_f < min.to_f
        end
        (req["stats"] || {}).each do |stat, min|
          v = YamiMUD.best_effort("warfare: stat") { @engine.rpg.value(c, stat.to_s) }.to_f
          out << "#{stat} #{min}" if v < min.to_f
        end
        if req["role"] && Permissions.rank(role_of(c)) < Permissions.rank(req["role"].to_s)
          out << "the #{req['role']} role"
        end
        if (h = req["condition"]) && (why = hook_refusal(:conditions, c, f, h.to_s, only: h.to_s))
          out << why
        end
        out
      end

      def character_by_id(cid)
        online(cid) ||
          YamiMUD.best_effort("warfare: load player") { (n = name_of(cid)) && @engine.players.load(n) }.then { |c| c.is_a?(Character) ? c : nil }
      end

      def name_of(cid)
        @factions.each_value { |f| (m = f.dig("members", cid)) && (return m["name"]) }
        nil
      end
    end
  end
end
