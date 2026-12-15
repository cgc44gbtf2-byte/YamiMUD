# frozen_string_literal: true

module YamiMUD
  # Property ownership and real estate (1.0.0): who owns which rooms, and
  # what that lets them do there. A property is one room or several
  # connected rooms of a property type (a house, a shop, a warehouse, a
  # farm, a hangar, vacant land, anything a game names), with owners
  # (characters, NPCs, factions, organisations, businesses, governments, in
  # shares), a market (listings, offers, auctions, escrow), leases, roles
  # and permissions, keys and codes, furnishings, remodelling, tiers, taxes,
  # maintenance and a history.
  #
  # Ownership is not sovereignty: a territory decides what may be done in
  # its land, and a change of its controller never touches the properties
  # in it. Precedence is fixed: the world, then territories (outermost
  # first), then the property.
  #
  # Genre-independent and classless: every type, tier, category, template
  # and policy is data from content packs (Property::PackDSL) and builders'
  # records. Without definitions the system is dormant (docs/PROPERTY.md).
  module Property
    # What a role may be allowed to do on a property.
    PERMS = %w[enter invite doors storage deposit withdraw furnish install business craft extract park mounts remodel tenants
               finances sell].freeze
    ROLES = %w[owner co_owner member tenant subtenant manager employee guest public].freeze
    STATES = %w[available owned leased vacant].freeze

    DEFAULT_ROLE_PERMS = {
      "owner" => PERMS, "co_owner" => PERMS - %w[sell], "tenant" => %w[enter invite doors storage deposit withdraw furnish install business craft extract park mounts],
      "subtenant" => %w[enter doors storage deposit withdraw craft park mounts],
      "manager" => %w[enter invite doors storage deposit withdraw furnish install business craft extract park mounts tenants finances],
      "employee" => %w[enter doors storage deposit business craft], "member" => %w[enter doors storage deposit craft],
      "guest" => %w[enter], "public" => []
    }.freeze
    # What owners keep while their property is leased.
    LEASED_OWNER_PERMS = %w[tenants finances sell].freeze

    KINDS = {
      type: { record: "property_type", dsl: :property_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "max_rooms" => { type: :int, min: 1, max: 10_000 }, "storage" => { type: :int, min: 0, max: 1_000_000 },
        "furnishing" => { type: :int, min: 0, max: 100_000 }, "occupancy" => { type: :int, min: 0, max: 100_000 },
        "price" => { type: :num, min: 0, max: 1_000_000_000 }, "rent" => { type: :num, min: 0, max: 1_000_000_000 },
        "appraisal" => { type: :num, min: 0, max: 1_000_000_000 }, "tax" => { type: :hash }, "maintenance" => { type: :hash },
        "services" => { type: :ids }, "tiers" => { type: :ids }, "roles" => { type: :hash }, "furnishings" => { type: :ids },
        "remodels" => { type: :ids }, "lease" => { type: :id }, "access" => { type: :ids }, "keys" => { type: :int, min: 0, max: 1000 },
        "teleport" => { type: :bool }, "attrs" => { type: :hash }, "order" => { type: :int }
      } },
      property: { record: "property", dsl: :property, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "type" => { type: :id },
        "rooms" => { type: :rooms }, "entrances" => { type: :exits }, "owners" => { type: :owners },
        "price" => { type: :num, min: 0, max: 1_000_000_000 }, "rent" => { type: :num, min: 0, max: 1_000_000_000 },
        "appraisal" => { type: :num, min: 0, max: 1_000_000_000 }, "listed" => { type: :bool }, "tier" => { type: :id },
        "storage" => { type: :int, min: 0, max: 1_000_000 }, "furnishing" => { type: :int, min: 0, max: 100_000 },
        "max_rooms" => { type: :int, min: 1, max: 10_000 }, "tax" => { type: :hash }, "maintenance" => { type: :hash },
        "services" => { type: :ids }, "roles" => { type: :hash }, "access" => { type: :ids }, "area" => { type: :id },
        "attrs" => { type: :hash }, "order" => { type: :int }
      } },
      tier: { record: "property_tier", dsl: :property_tier, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rank" => { type: :int, min: 0, max: 1000 },
        "cost" => { type: :hash }, "materials" => { type: :hash }, "requires" => { type: :json }, "seconds" => { type: :num, min: 0, max: 31_536_000 },
        "rooms" => { type: :int, min: 0, max: 10_000 }, "storage" => { type: :int, min: 0, max: 1_000_000 },
        "furnishing" => { type: :int, min: 0, max: 100_000 }, "occupancy" => { type: :int, min: 0, max: 100_000 },
        "value" => { type: :num, min: 0, max: 100 }, "security" => { type: :int, min: 0, max: 100 }, "access" => { type: :ids },
        "facilities" => { type: :ids }, "order" => { type: :int }
      } },
      furnishing: { record: "furnishing_category", dsl: :furnishing_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "items" => { type: :refs }, "tags" => { type: :ids },
        "slots" => { type: :int, min: 0, max: 1000 }, "max" => { type: :int, min: 0, max: 10_000 }, "flags" => { type: :ids },
        "order" => { type: :int }
      } },
      lease: { record: "lease_template", dsl: :lease_template, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "period" => { type: :num, min: 0.01, max: 87_600 },
        "periods" => { type: :int, min: 0, max: 10_000 }, "deposit" => { type: :num, min: 0, max: 100 },
        "grace" => { type: :num, min: 0, max: 87_600 }, "late_fee" => { type: :num, min: 0, max: 1_000_000 },
        "renew" => { type: :bool }, "sublease" => { type: :bool }, "evict_after" => { type: :int, min: 1, max: 1000 }
      } },
      service: { record: "property_service", dsl: :property_service, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: %w[utility insurance business service] },
        "amount" => { type: :num, min: 0, max: 1_000_000_000 }, "currency" => { type: :id }, "every" => { type: :num, min: 0.01, max: 87_600 },
        "to" => { type: :id }, "covers" => { type: :num, min: 0, max: 1_000_000_000 }
      } },
      remodel: { record: "remodel_template", dsl: :remodel_template, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "action" => { type: :choice, in: %w[rename describe extension remove_extension connect door environment storage furnishing] },
        "cost" => { type: :hash }, "materials" => { type: :hash }, "requires" => { type: :json }, "seconds" => { type: :num, min: 0, max: 31_536_000 },
        "permit" => { type: :bool }, "amount" => { type: :int, min: 0, max: 1_000_000 }, "room_name" => { type: :string },
        "room_description" => { type: :text }, "attrs" => { type: :hash }
      } },
      policy: { record: "property_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "sweep" => { type: :num, min: 5, max: 86_400 }, "fee" => { type: :num, min: 0, max: 100 },
        "fee_to" => { type: :string }, "buy_at" => { type: :choice, in: %w[property agent anywhere] },
        "agents" => { type: :refs }, "agent_fee" => { type: :num, min: 0, max: 100 }, "key" => { type: :ref },
        "recovery_room" => { type: :ref }, "teleport" => { type: :bool }, "staff_role" => { type: :choice, in: Permissions::ROLES },
        "history_size" => { type: :int, min: 0, max: 10_000 }, "audit_size" => { type: :int, min: 0, max: 100_000 },
        "statement_size" => { type: :int, min: 0, max: 10_000 }, "offer_hours" => { type: :num, min: 0.01, max: 8760 },
        "guest_hours" => { type: :num, min: 0.01, max: 87_600 }, "code_minutes" => { type: :num, min: 1, max: 10_080 },
        "auction_hours" => { type: :num, min: 0.01, max: 8760 }, "max_catchup" => { type: :int, min: 1, max: 1000 },
        "downtime_charges" => { type: :bool }, "majority" => { type: :num, min: 1, max: 100 }, "keys" => { type: :int, min: 0, max: 1000 },
        "show_in_room" => { type: :bool }, "announce" => { type: :bool }, "protocol" => { type: :bool }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "sweep" => 60.0, "fee" => 0.0, "fee_to" => "territory", "buy_at" => "property", "agents" => [],
      "agent_fee" => 0.0, "key" => nil, "recovery_room" => nil, "teleport" => false, "staff_role" => "admin",
      "history_size" => 200, "audit_size" => 5000, "statement_size" => 100, "offer_hours" => 24.0, "guest_hours" => 24.0,
      "code_minutes" => 10.0, "auction_hours" => 24.0, "max_catchup" => 3, "downtime_charges" => false, "majority" => 51.0,
      "keys" => 5, "show_in_room" => true, "announce" => true, "protocol" => true
    }.freeze

    TYPE_DEFAULTS = { "max_rooms" => 1, "storage" => 50, "furnishing" => 10, "occupancy" => 0, "keys" => nil, "teleport" => false }.freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids, :refs, :rooms, :exits then :list
        when :ref then :ref
        when :hash, :owners then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    OWNER = Territory::CONTROLLER

    module_function

    def field(name, spec, v)
      case spec[:type]
      when :exits
        Array(v).map do |e|
          s = e.to_s.downcase
          raise ValidationError, "#{name}: #{e} is area:room:direction" unless s.match?(/\A[a-z0-9_-]+:[a-z0-9_-]+:[a-z0-9_]+\z/)

          s
        end.uniq
      when :owners then owners!(v, name)
      when :rooms then Territory.field(name, spec, v)
      else Territory.field(name, spec, v)
      end
    end

    # {owner ref => share}: shares are positive and add up to 100.
    def owners!(v, what = "owners")
      h = v.is_a?(Hash) ? v : Array(v).to_h { |r| [r, nil] }
      out = {}
      h.each do |ref, share|
        r = ref.to_s
        raise ValidationError, "#{what}: #{r} is kind:id (c:<character id>, npc:<id>, faction:<id>, org:<name>, biz:<id>, gov:<id>)" unless OWNER.match?(r)

        out[r] = share
      end
      unset = out.count { |_, s| s.nil? }
      given = out.values.compact.sum(&:to_f)
      out.each_key { |k| out[k] = ((100.0 - given) / unset).round(6) if out[k].nil? } if unset.positive?
      out.transform_values! { |s| Float(s) }
      raise ValidationError, "#{what}: shares must be positive" if out.values.any? { |s| s <= 0 }
      raise ValidationError, "#{what}: shares add up to #{out.values.sum.round(3)}, not 100" if !out.empty? && (out.values.sum - 100.0).abs > 0.01

      out
    end

    def num!(v, what, min: nil, max: nil) = Extraction.num!(v, what, min: min, max: max)
    def keys!(h, allowed, what) = Extraction.keys!(h, allowed, what)
    def money!(h, what) = Territory.money!(h, what)
    def materials!(h, what) = Territory.materials!(h, what)

    CHARGE_KEYS = %w[amount rate currency every grace to failures exempt].freeze
    FAILURE_KEYS = %w[condition].freeze

    # tax / maintenance: {amount or rate (percent of the appraisal), currency,
    # every (hours), grace (hours), to ("territory", a treasury id or "none"),
    # failures, exempt (owner kinds)}
    def check_charge!(h, what)
      keys!(h, CHARGE_KEYS, what)
      num!(h["amount"], "#{what}.amount", min: 0, max: 1_000_000_000) if h.key?("amount")
      num!(h["rate"], "#{what}.rate", min: 0, max: 100) if h.key?("rate")
      num!(h["every"], "#{what}.every", min: 0.01, max: 87_600) if h.key?("every")
      num!(h["grace"], "#{what}.grace", min: 0, max: 87_600) if h.key?("grace")
      raise ValidationError, "#{what}.exempt is a list of owner kinds" if h.key?("exempt") && !h["exempt"].is_a?(Array)
      if (f = h["failures"])
        keys!(f, FAILURE_KEYS, "#{what}.failures")
        f.each { |k, v| num!(v, "#{what}.failures.#{k}", min: -100_000, max: 100_000) }
      end
      h
    end

    def check_roles!(h, what)
      raise ValidationError, "#{what} is {role or group: [permissions]}" unless h.is_a?(Hash)

      h.each do |role, perms|
        raise ValidationError, "#{what}: #{role} is a role, a group or condition:<id>" unless Gear::ID.match?(role.to_s.delete_prefix("condition:"))
        raise ValidationError, "#{what}.#{role} is a list of permissions" unless perms.is_a?(Array)

        bad = perms.map(&:to_s) - PERMS
        raise ValidationError, "#{what}.#{role}: unknown permissions #{bad.join(', ')} (#{PERMS.join(', ')})" unless bad.empty?
      end
      h
    end

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      Registry.check_shape!(kind, rec)
      rec
    end
  end
end
