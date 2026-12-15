# frozen_string_literal: true

require "digest"
require "securerandom"

module YamiMUD
  module Property
    # Owners, roles, permissions, keys, codes and guests (mixed into
    # Property::System). Docs: docs/PROPERTY.md#permissions.
    #
    # Owners are "kind:id" (the territory system's controllers, which it
    # also decides membership of: c:, faction:, org:, alliance:, a pack's
    # own kinds), plus npc:<prototype or id> and biz:<business id>.
    #
    # A character's roles on a property: owner (acting for owners holding
    # at least the policy's majority share), co_owner (acting for any
    # owner), member (belonging to an owner: a faction's members),
    # tenant and subtenant (the lease's), manager and employee (appointed),
    # guest (invited, or with the access code), any custom group, and
    # public. Each role has permissions: the property's owners' over its
    # definition's over its type's over the defaults (Property::PERMS).
    # While leased, owners keep only LEASED_OWNER_PERMS.
    #
    # Precedence: the world and territories first (their own movement,
    # construction, parking, trade, extraction policies), then the
    # property. Staff pass the property's own rules, never the world's.
    module Access
      TOPIC_OF = { "remodel" => "construction", "install" => "construction", "business" => "trade", "park" => "parking",
                   "mounts" => "mounts", "extract" => "extraction" }.freeze

      DENIED = {
        "enter" => "%s is private.", "invite" => "You can't invite anyone to %s.", "doors" => "%s's doors aren't yours to work.",
        "storage" => "You can't use the storage of %s.", "deposit" => "You can't leave things in %s.",
        "withdraw" => "You can't take things from %s.", "furnish" => "You can't furnish %s.", "install" => "You can't install equipment in %s.",
        "business" => "You can't trade from %s.", "craft" => "You can't use the workshops of %s.", "extract" => "You can't take resources from %s.",
        "park" => "You can't leave vehicles in %s.", "mounts" => "You can't keep mounts or companions in %s.",
        "remodel" => "You can't remodel %s.", "tenants" => "You don't manage %s.", "finances" => "You don't manage the finances of %s.",
        "sell" => "%s isn't yours to sell."
      }.freeze

      def tsys = @engine.territories

      def role_of(c) = tsys.role_of(c)
      def staff?(c) = c.is_a?(Character) && Permissions.rank(role_of(c)) >= Permissions.rank(policy("staff_role"))

      def business(id) = YamiMUD.best_effort("property: business") { @engine.economy.businesses.get(id) }

      def member?(c, ref)
        return false unless c && ref

        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c" then c.is_a?(Character) && c.id == id
        when "npc" then c.is_a?(Mobile) && (c.id == id || c.proto_id == id)
        when "biz"
          b = business(id) or return false
          c.respond_to?(:id) && ((b["owners"] || {}).key?(c.id) || (b["members"] || {}).key?(c.id))
        else tsys.member?(c, ref)
        end
      end

      def acts_for?(c, ref)
        return false unless c.is_a?(Character) && ref

        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c" then c.id == id
        when "npc" then false
        when "biz" then (b = business(id)) ? (b["owners"] || {}).key?(c.id) : false
        else tsys.acts_for?(c, ref)
        end
      end

      # The share of a property c acts for (0-100).
      def share_of(c, p) = p.owners.sum { |ref, s| acts_for?(c, ref) ? s.to_f : 0.0 }

      # The share the policy's majority needs: exactly as configured (a
      # property of three equal owners has no majority owner at 51%).
      def majority_share = policy("majority").to_f.clamp(1.0, 100.0)

      def majority?(c, p) = p.owned? && share_of(c, p) + 1e-6 >= majority_share

      # The character an operation was started by: in the world, or as
      # saved (an offline character is checked as they were when they
      # left). nil if they no longer exist.
      def character_for(id, name = nil)
        return nil if id.to_s.empty?

        c = world.find(id.to_s)
        return c if c.is_a?(Character)

        name = name.to_s
        if name.empty?
          name = YamiMUD.best_effort("property: saved name") { tsys.respond_to?(:saved_name_of) ? tsys.saved_name_of(id).to_s : "" }.to_s
        end
        return nil if name.empty?

        loaded = YamiMUD.best_effort("property: saved character") { @engine.players.load(name) }
        loaded.is_a?(Character) && loaded.id == id.to_s ? loaded : nil
      end

      # Whether the character who started something still may finish it.
      def still_allowed?(id, name, p, perm, majority: false)
        c = character_for(id, name) or return false
        return true if staff?(c)
        return false if majority && !majority?(c, p)

        allowed?(c, p, perm)
      end

      # What c may hand out to others: only permissions c holds, never
      # `sell`, unless c holds the majority (or is staff).
      def check_grant!(c, p, perms)
        return if staff?(c) || majority?(c, p)
        raise ValidationError, "Only its owners let others sell #{p.name}." if perms.include?("sell")

        extra = perms - perms_for(c, p)
        raise ValidationError, "You can't give others what you may not do yourself (#{extra.join(', ')})." unless extra.empty?
      end

      def perms!(perms)
        list = Array(perms).map(&:to_s).uniq
        bad = list - PERMS
        raise ValidationError, "Permissions: #{PERMS.join(', ')}." unless bad.empty?

        list
      end

      def lease_member?(c, lease) = lease && (member?(c, lease["tenant"]) || acts_for?(c, lease["tenant"]))

      def roles_of(c, p)
        out = []
        if p.owned?
          if majority?(c, p) then out << "owner"
          elsif share_of(c, p).positive? then out << "co_owner"
          elsif p.owners.keys.any? { |r| member?(c, r) } then out << "member"
          end
        end
        if (l = p.st["lease"])
          out << "tenant" if lease_member?(c, l)
          out << "subtenant" if lease_member?(c, l["sub"])
        end
        if c.respond_to?(:id)
          (r = (p.st["roles"] || {})[c.id]) && out << r
          t = now
          g = (p.st["guests"] || {})[c.id]
          out << "guest" if g && (g.to_f.zero? || g.to_f > t)
          (p.st["groups"] || {}).each { |name, gr| out << "group:#{name}" if Array(gr["members"]).include?(c.id) }
        end
        out << "public"
        out.uniq
      end

      def role_perms(p, role)
        if role.start_with?("group:")
          return Array((p.st["groups"] || {}).dig(role.delete_prefix("group:"), "perms"))
        end

        (p.st["perms"] || {})[role] || p.defn["roles"]&.[](role) || p.type["roles"]&.[](role) || DEFAULT_ROLE_PERMS[role] || []
      end

      # Every permission c holds on p.
      def perms_for(c, p)
        perms = []
        roles_of(c, p).each do |role|
          list = role_perms(p, role)
          list &= LEASED_OWNER_PERMS if p.leased? && %w[owner co_owner member].include?(role)
          perms.concat(list)
        end
        # (conditions a pack defines: "condition:<id>" roles)
        ((p.type["roles"] || {}).merge(p.defn["roles"] || {}).merge(p.st["perms"] || {})).each do |role, list|
          next unless role.start_with?("condition:")

          hook = @defs.hooks[:conditions][role.delete_prefix("condition:")] or next
          ok = guarded("property_condition #{role}") { hook.call(c, p, nil, api) }
          perms.concat(Array(list)) if ok == true
        end
        perms.uniq
      end

      def access_methods(p)
        list = Array(p["access"])
        list = %w[key code guest] if list.empty?
        list | Array(current_tier(p)&.[]("access"))
      end

      def valid_key?(c, p)
        proto = policy("key") or return false
        c.respond_to?(:items) && c.items.any? { |i| i.proto_id == proto && i["property"] == p.id && i["kv"].to_i == p.st["kv"].to_i }
      end

      def code_ok?(c, p)
        u = (p.st["code_ok"] || {})[c.respond_to?(:id) ? c.id : nil]
        u && u.to_f > now
      end

      # Whether c may enter p by a mechanism rather than a role.
      def entry_by_access?(c, p)
        m = access_methods(p)
        return true if m.include?("key") && valid_key?(c, p)
        return true if m.include?("code") && code_ok?(c, p)

        (m - %w[key code guest]).any? do |name|
          hook = @defs.hooks[:access][name] or next false
          guarded("property_access #{name}") { hook.call(c, p, api) } == true
        end
      end

      def allowed?(c, p, perm)
        return true if staff?(c)
        # (nobody owns it: anyone may look round; only staff may change it)
        return perm == "enter" if !p.owned? && !p.leased?
        return true if perms_for(c, p).include?(perm)

        perm == "enter" && entry_by_access?(c, p)
      end

      # Why the world or a territory forbids a topic here (nil: they don't).
      def outer_refusal(c, room, topic)
        return nil unless topic

        t = tsys
        if t.respond_to?(:active?) && t.active?
          ok, why, = t.permit(c, topic, room, quiet: true)
          return why unless ok
          return nil
        end
        return "That isn't allowed here." if world.restricted?(room, "no_#{topic}") || world.rules(room)[topic] == false

        nil
      end

      # [ok, why, property]: may c do `perm` in `room`? Characters (and
      # those acting for one) are checked; other NPCs are the world's.
      def permit(c, perm, room, quiet: false)
        return [true, nil, nil] unless active? && room

        if (why = outer_refusal(c, room, TOPIC_OF[perm.to_s]))
          return [false, why, nil]
        end
        p = at(room) or return [true, nil, nil]
        return [true, nil, p] if allowed?(c, p, perm.to_s)

        publish(:property_access_denied, property: p.id, actor: c, permission: perm.to_s, room: room.id) unless quiet
        [false, format(DENIED[perm.to_s] || "%s doesn't allow that.", p.name), p]
      end

      def permit?(c, perm, room) = permit(c, perm, room, quiet: true)[0]

      def require!(c, p, perm)
        raise ValidationError, format(DENIED[perm.to_s], p.name) unless allowed?(c, p, perm.to_s)
      end

      # -- guests, roles, groups and permissions ----------------------------------------------------

      def invite!(c, p, who, hours: nil)
        require!(c, p, "invite")
        hrs = (hours || policy("guest_hours")).to_f
        raise ValidationError, "A guest stays more than no time and at most ten years." if hrs <= 0 || hrs > 87_600

        (p.st["guests"] ||= {})[who.id] = (now + (hrs * 3600)).round
        history!(p, "guest", by: actor_ref(c), to: "c:#{who.id}", hours: hrs.round(2))
        dirty!(p)
        publish(:property_guest_invited, property: p.id, character: who.id, hours: hrs, by: c)
        p.st["guests"][who.id]
      end

      def revoke!(c, p, who_id)
        require!(c, p, "invite")
        raise ValidationError, "They aren't a guest of #{p.name}." unless (p.st["guests"] || {}).delete(who_id)

        (p.st["code_ok"] || {}).delete(who_id)
        history!(p, "revoked", by: actor_ref(c), to: "c:#{who_id}")
        dirty!(p)
        publish(:property_guest_revoked, property: p.id, character: who_id, by: c)
        true
      end

      def set_role!(c, p, who, role)
        require!(c, p, "tenants")
        role = role.to_s
        raise ValidationError, "Roles: manager, employee or none." unless %w[manager employee none].include?(role)

        owner = majority?(c, p) || staff?(c)
        raise ValidationError, "Only its owners appoint managers." if role == "manager" && !owner
        raise ValidationError, "Only its owners dismiss a manager." if (p.st["roles"] || {})[who.id] == "manager" && !owner
        raise ValidationError, "You can't change your own role." if who.equal?(c) && !owner

        check_grant!(c, p, role_perms(p, role)) unless role == "none"
        roles = (p.st["roles"] ||= {})
        role == "none" ? roles.delete(who.id) : roles[who.id] = role
        history!(p, "role", by: actor_ref(c), to: "c:#{who.id}", role: role)
        dirty!(p)
        true
      end

      # Everything is checked before anything changes: a manager or a
      # group's member can't give a group (their own, or one they join)
      # more than they may do themselves.
      def set_group!(c, p, name, members: nil, perms: nil)
        require!(c, p, "tenants")
        Gear.id!(name, "group")
        old = (p.st["groups"] || {})[name] || { "members" => [], "perms" => [] }
        new_members = members ? Array(members).map(&:to_s).uniq : Array(old["members"])
        new_perms = perms.nil? ? Array(old["perms"]) : perms!(perms)
        check_grant!(c, p, new_perms) if perms || (new_members - Array(old["members"])).any?
        g = ((p.st["groups"] ||= {})[name] = { "members" => new_members, "perms" => new_perms })
        history!(p, "group", by: actor_ref(c), group: name, members: g["members"].size, perms: g["perms"].join(","))
        dirty!(p)
        g
      end

      # The owners change what a role may do.
      def set_perms!(c, p, role, perms)
        raise ValidationError, "Only its owners set its permissions." unless majority?(c, p) || staff?(c)
        raise ValidationError, "Roles: #{(ROLES - %w[owner]).join(', ')}." unless (ROLES - %w[owner]).include?(role.to_s)

        perms = perms!(perms) unless perms.nil?
        if perms.nil?
          (p.st["perms"] || {}).delete(role.to_s)
        else
          (p.st["perms"] ||= {})[role.to_s] = perms
        end
        history!(p, "permissions", by: actor_ref(c), role: role.to_s, perms: perms&.join(",") || "default")
        dirty!(p)
        publish(:property_permissions_changed, property: p.id, role: role.to_s, perms: perms, by: c)
        role_perms(p, role.to_s)
      end

      # -- keys and codes ---------------------------------------------------------------------------

      def key_limit(p) = (p["keys"] || policy("keys")).to_i

      def make_key!(c, p)
        require!(c, p, "doors")
        proto = policy("key") or raise ValidationError, "This world has no keys for properties."
        raise ValidationError, "#{p.name} has all the keys its locks allow (#{key_limit(p)}): change the locks first." if p.st["keys"].to_i >= key_limit(p)

        item = world.spawn(proto, into: c, spawned_by: "property_key")
        item["property"] = p.id
        item["kv"] = p.st["kv"].to_i
        item.name = "a key to #{p.name}"
        p.st["keys"] = p.st["keys"].to_i + 1
        history!(p, "key", by: actor_ref(c), keys: p.st["keys"])
        dirty!(p)
        item
      end

      # New locks: every key made before stops working.
      def rekey!(c, p)
        require!(c, p, "doors")
        p.st["kv"] = p.st["kv"].to_i + 1
        p.st["keys"] = 0
        history!(p, "rekeyed", by: actor_ref(c))
        dirty!(p)
        publish(:property_rekeyed, property: p.id, by: c)
        true
      end

      def code_digest(salt, code) = Digest::SHA256.hexdigest("#{salt}:#{code}")

      def set_code!(c, p, code)
        require!(c, p, "doors")
        if code.nil? || code.to_s.empty?
          p.st.delete("code")
        else
          raise ValidationError, "A code is 4 to 32 letters or digits." unless code.to_s.match?(/\A[A-Za-z0-9]{4,32}\z/)

          salt = SecureRandom.hex(8)
          p.st["code"] = { "salt" => salt, "hash" => code_digest(salt, code.to_s) }
        end
        p.st.delete("code_ok")
        history!(p, "code", by: actor_ref(c), set: !p.st["code"].nil?)
        dirty!(p)
        true
      end

      def enter_code!(c, p, code)
        raise ValidationError, "#{p.name} takes no code." unless (h = p.st["code"]) && access_methods(p).include?("code")
        raise ValidationError, "Wrong code." unless code_digest(h["salt"], code.to_s) == h["hash"]

        (p.st["code_ok"] ||= {})[c.id] = (now + (policy("code_minutes").to_f * 60)).round
        dirty!(p)
        true
      end

      def actor_ref(by)
        case by
        when Character then "c:#{by.id}"
        when nil then "system"
        else by.to_s
        end
      end

      def owner_name(ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "biz" then business(id)&.[]("name") || id
        when "npc" then (n = world.find(id)) ? n.name : (world.prototype(id)&.name || id)
        else tsys.controller_name(ref)
        end
      end

      def owners_text(p)
        return "nobody" unless p.owned?

        p.owners.map { |r, s| p.owners.size > 1 ? "#{owner_name(r)} (#{s.round(1)}%)" : owner_name(r) }.join(", ")
      end
    end
  end
end
