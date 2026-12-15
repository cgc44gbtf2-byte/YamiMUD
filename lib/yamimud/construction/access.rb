# frozen_string_literal: true

module YamiMUD
  module Construction
    # Who may do what at a structure (mixed into Construction::System).
    # Docs: docs/CONSTRUCTION.md#access-and-security.
    #
    # A structure on a property asks the property (its owners, tenants,
    # roles, keys, codes and guests are the property's own). A structure
    # on open land has roles of its own: owner, co_owner, tenant, employee,
    # faction (members of the owning group), party (the party of an owner
    # in the game), guest (invited, for a time) and public; each role's
    # permissions come from the structure, else its blueprint, else the
    # defaults. Nobody can give what they don't hold.
    module Access
      DENIED = {
        "enter" => "%s is private.", "use" => "%s isn't yours to use.", "storage" => "You can't use the storage of %s.",
        "collect" => "You can't collect from %s.", "build" => "%s isn't yours to build on.", "manage" => "%s isn't yours to manage.",
        "demolish" => "%s isn't yours to take down."
      }.freeze

      def property_of(st) = st["property"] && props.active? ? props.estate(st["property"]) : nil

      # Owner references of a structure (the property's owners, for one on a property).
      def owners_of(st)
        p = property_of(st)
        return p.owners.keys if p

        ([st["owner"]] + Array(st["co_owners"])).compact.uniq
      end

      def roles_of(c, st)
        return [] unless c.is_a?(Character)

        out = []
        out << "owner" if st["owner"] && acts_for?(c, st["owner"])
        out << "co_owner" if Array(st["co_owners"]).any? { |ref| acts_for?(c, ref) }
        if (r = (st["roles"] || {})[c.id]) && ROLES.include?(r["role"])
          out << r["role"]
        end
        g = (st["guests"] || {})[c.id]
        out << "guest" if g && g["until"].to_f > now
        out << "faction" if owners_of(st).any? { |ref| !ref.start_with?("c:") && member_of?(c, ref) }
        out << "party" if party_with_owner?(c, st)
        out << "public"
        out.uniq
      end

      def party_with_owner?(c, st)
        parties = YamiMUD.best_effort("construction: parties") { @engine.parties }
        return false unless parties.respond_to?(:same_party?)

        owners_of(st).any? do |ref|
          next false unless ref.start_with?("c:")

          o = world.find(ref.delete_prefix("c:"))
          o.is_a?(Character) && !o.equal?(c) && YamiMUD.best_effort("construction: party") { parties.same_party?(c, o) } == true
        end
      end

      def role_perms(st, role)
        custom = (st["perms"] || {})[role]
        return custom if custom

        bp = @defs.blueprint(st["blueprint"])
        Array(bp&.dig("access", "roles", role) || DEFAULT_ROLES[role])
      end

      def perms_for(c, st) = roles_of(c, st).flat_map { |r| role_perms(st, r) }.uniq

      def hook_access?(c, st, perm)
        @defs.hooks[:access].any? { |id, hook| guarded("construction_access #{id}") { hook.call(c, structure_view(st), perm, api) } == true }
      end

      def can?(c, st, perm)
        perm = perm.to_s
        return true if staff?(c)
        return false unless c.is_a?(Character)

        if (p = property_of(st))
          return false unless props.allowed?(c, p, PROPERTY_PERM.fetch(perm))
          return props.majority?(c, p) if perm == "demolish" && p.owned?

          return true
        end
        return true if perm == "enter" && abandoned?(st)
        return true if perms_for(c, st).include?(perm)
        return true if perm == "enter" && valid_key?(c, st)

        hook_access?(c, st, perm)
      end

      def require!(c, st, perm)
        raise ValidationError, format(DENIED[perm.to_s] || "%s doesn't allow that.", st["name"]) unless can?(c, st, perm)
      end

      def own_access!(st)
        raise ValidationError, "#{st['name']} stands on #{property_of(st).name}: its access is the property's ('property permissions')." if property_of(st)
      end

      # -- roles, guests and permissions ---------------------------------------------------------

      # How high c stands at a structure: the index in ROLES of the
      # highest role c holds (owner 0 ... public 7); staff stand above all.
      def rank_of(c, st)
        return -1 if staff?(c)

        roles_of(c, st).filter_map { |r| ROLES.index(r) }.min || ROLES.size
      end

      # Only someone who stands above a role decides about it (who holds
      # it, what it may do): never an equal, never someone below.
      def outrank!(c, st, role, what)
        return if rank_of(c, st) < ROLES.index(role.to_s)

        raise ValidationError, "Only someone above the #{role.to_s.tr('_', ' ')}s of #{st['name']} may #{what}."
      end

      # The role a character has been appointed to (nil: none).
      def appointed_role(st, who_id)
        return "owner" if st["owner"] == "c:#{who_id}"
        return "co_owner" if Array(st["co_owners"]).include?("c:#{who_id}")

        r = (st["roles"] || {})[who_id]
        r && ROLES.include?(r["role"]) ? r["role"] : nil
      end

      # Appoints `who` (a character) to a role, or takes it away ("none").
      # Whoever does it must stand above the role `who` has now and above
      # the role they give, and hold every permission that role carries.
      def set_role!(c, st, who, role)
        own_access!(st)
        require!(c, st, "manage")
        role = role.to_s.downcase
        raise ValidationError, "You can't change your own role." if who.id == c.id && !staff?(c)
        raise ValidationError, "Roles: co_owner, tenant, employee (or none)." unless %w[co_owner tenant employee none].include?(role)

        cur = appointed_role(st, who.id)
        raise ValidationError, "#{who.name} owns #{st['name']}." if cur == "owner"

        outrank!(c, st, cur, "change #{who.name}'s role") if cur
        if role == "none"
          (st["roles"] || {}).delete(who.id)
          st["co_owners"] = Array(st["co_owners"]) - ["c:#{who.id}"]
        else
          outrank!(c, st, role, "appoint one")
          check_grant!(c, st, role_perms(st, role))
          (st["roles"] ||= {})[who.id] = { "role" => role, "name" => who.name, "by" => c.id, "t" => now.round }
          st["co_owners"] = role == "co_owner" ? (Array(st["co_owners"]) + ["c:#{who.id}"]).uniq : Array(st["co_owners"]) - ["c:#{who.id}"]
        end
        reindex!
        history!(st, "role", who: who.name, role: role, by: actor_ref(c))
        audit!(:role, by: c, structure: st["id"], who: who.id, role: role)
        publish(:construction_access_changed, structure: st["id"], by: c, who: who.id, role: role)
        role
      end

      # What c may hand out: only permissions c holds (staff: anything).
      def check_grant!(c, st, perms)
        return if staff?(c)

        over = Array(perms).map(&:to_s) - perms_for(c, st)
        raise ValidationError, "You can't give what you don't hold (#{over.join(', ')})." unless over.empty?
      end

      def perms!(list)
        perms = Array(list).flat_map { |x| x.to_s.downcase.split(/[\s,]+/) }.reject(&:empty?).uniq
        bad = perms - PERMISSIONS
        raise ValidationError, "Unknown permissions: #{bad.join(', ')} (#{PERMISSIONS.join(', ')})." unless bad.empty?

        perms
      end

      # A role's permissions at this structure ("default" puts back the
      # blueprint's). Either way the same rules hold: whoever does it
      # stands above the role, holds everything the role would then carry,
      # and only the owner decides who may take the structure down.
      def set_perms!(c, st, role, perms)
        own_access!(st)
        require!(c, st, "manage")
        role = role.to_s.downcase
        raise ValidationError, "Roles: #{(ROLES - ['owner']).join(', ')}." unless ROLES.include?(role) && role != "owner"

        reset = perms.to_s == "default" || perms == ["default"]
        list = if reset
                 bp = @defs.blueprint(st["blueprint"])
                 Array(bp&.dig("access", "roles", role) || DEFAULT_ROLES[role]).map(&:to_s)
               else
                 perms!(perms)
               end
        outrank!(c, st, role, "change what they may do")
        check_grant!(c, st, list)
        raise ValidationError, "Only the owner decides who may take #{st['name']} down." if list.include?("demolish") && rank_of(c, st).positive?

        reset ? (st["perms"] || {}).delete(role) : (st["perms"] ||= {})[role] = list
        history!(st, "permissions", role: role, perms: list.join(","), by: actor_ref(c))
        audit!(:permissions, by: c, structure: st["id"], role: role, perms: list.join(","), reset: reset ? true : nil)
        publish(:construction_access_changed, structure: st["id"], by: c, role: role, permissions: list)
        list
      end

      # An invitation gives the guest role, so the inviter must stand above
      # guests and hold everything a guest may do here.
      def invite!(c, st, who, hours: nil)
        own_access!(st)
        require!(c, st, "manage")
        outrank!(c, st, "guest", "invite one")
        check_grant!(c, st, role_perms(st, "guest"))
        h = (hours || policy("guest_hours")).to_f.clamp(0.01, 8760)
        (st["guests"] ||= {})[who.id] = { "name" => who.name, "until" => (now + (h * 3600)).round, "by" => c.id }
        st["guests"].reject! { |_, g| g["until"].to_f <= now }
        structure_dirty!(st)
        audit!(:guest, by: c, structure: st["id"], who: who.id, hours: h.round(2))
        publish(:construction_access_changed, structure: st["id"], by: c, who: who.id, role: "guest")
        st["guests"][who.id]
      end

      def revoke!(c, st, who_id)
        own_access!(st)
        require!(c, st, "manage")
        outrank!(c, st, "guest", "turn one out")
        gone = (st["guests"] || {}).delete(who_id.to_s)
        structure_dirty!(st)
        !gone.nil?
      end

      # -- locks and keys --------------------------------------------------------------------------

      def valid_key?(c, st)
        proto = policy("key") or return false
        c.respond_to?(:items) && c.items.any? { |i| i.proto_id == proto && i["structure"] == st["id"] && i["kv"].to_i == st["kv"].to_i }
      end

      def make_key!(c, st)
        own_access!(st)
        require!(c, st, "manage")
        proto = policy("key") or raise ValidationError, "This world has no keys for structures."
        lim = policy("keys").to_i
        raise ValidationError, "#{st['name']} has all the keys its locks allow (#{lim}): change the locks first." if st["keys"].to_i >= lim

        item = world.spawn(proto, into: c, spawned_by: "construction_key")
        item["structure"] = st["id"]
        item["kv"] = st["kv"].to_i
        item.name = "a key to #{st['name']}"
        st["keys"] = st["keys"].to_i + 1
        history!(st, "key", by: actor_ref(c), keys: st["keys"])
        item
      end

      # New locks: every key made before stops working.
      def rekey!(c, st)
        own_access!(st)
        require!(c, st, "manage")
        st["kv"] = st["kv"].to_i + 1
        st["keys"] = 0
        history!(st, "rekeyed", by: actor_ref(c))
        true
      end

      # The doors a structure made: [[room, exit]].
      def doors_of(st)
        Array(st["doors"]).filter_map do |rid, dir|
          r = world.room(rid) or next
          ex = r.exits[dir] or next
          [r, ex]
        end
      end

      def set_locked!(c, st, locked)
        require!(c, st, "manage") unless valid_key?(c, st)
        doors = doors_of(st)
        raise ValidationError, "#{st['name']} has no doors to lock." if doors.empty?

        doors.each do |r, ex|
          if locked
            ex.set_flag("closed")
            ex.set_flag("locked")
          else
            ex.clear_flag("locked")
          end
          r.area&.room_changed(r)
        end
        st["locked"] = locked ? true : false
        structure_dirty!(st)
        locked
      end

      # Whether c may go into a room of a structure that restricts it to a role.
      def restricted_refusal(c, st, room)
        need = (st["restricted"] || {})[room.id] or return nil
        return nil if staff?(c)

        if (p = property_of(st))
          perm = %w[owner co_owner].include?(need) ? "remodel" : (%w[tenant employee].include?(need) ? "storage" : "enter")
          return props.allowed?(c, p, perm) ? nil : "#{room.name} is kept for the #{need.tr('_', ' ')}s of #{st['name']}."
        end
        rank = ROLES.index(need)
        ok = roles_of(c, st).any? { |r| ROLES.index(r) <= rank }
        ok ? nil : "#{room.name} is kept for the #{need.tr('_', ' ')}s of #{st['name']}."
      end

      def set_restricted!(c, st, room, role)
        require!(c, st, "manage")
        raise ValidationError, "#{room.name} is not a room of #{st['name']}." unless Array(st["rooms"]).include?(room.id)

        role = role.to_s.downcase
        # (a room kept for those above you is not yours to open or re-assign)
        if (cur = (st["restricted"] || {})[room.id]) && !property_of(st) && rank_of(c, st) > ROLES.index(cur)
          raise ValidationError, "#{room.name} is kept for the #{cur.tr('_', ' ')}s of #{st['name']}: it isn't yours to change."
        end
        if %w[none public].include?(role)
          (st["restricted"] || {}).delete(room.id)
        else
          raise ValidationError, "Keep it for: #{(ROLES - ['public']).join(', ')} (or none)." unless ROLES.include?(role)
          raise ValidationError, "You can't shut yourself out." unless staff?(c) || property_of(st) || roles_of(c, st).any? { |r| ROLES.index(r) <= ROLES.index(role) }

          (st["restricted"] ||= {})[room.id] = role
        end
        history!(st, "restricted", room: room.id, role: role, by: actor_ref(c))
        role
      end
    end
  end
end
