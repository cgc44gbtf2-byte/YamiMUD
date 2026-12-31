# frozen_string_literal: true

module YamiMUD
  # Parties (1.0.0): players adventuring together. One framework, all of
  # it data: creating, inviting, joining and leaving; leaders, assistants
  # and organizational roles; party chat, announcements, ready checks and
  # marks; following and moving together; assisting, protecting and
  # sharing encounters; reward and loot distribution; companions; the
  # interfaces a future instance or dungeon system builds on; persistence
  # through restarts and hot reboots; GMCP and the Studio.
  #
  # A party is a group of characters, never a character class: party roles
  # are labels that restrict nothing, and membership grants no statistic,
  # ability, access or movement a character doesn't have alone. Every role,
  # reward type and the policy are definitions: declared by content packs
  # (Parties::PackDSL) and refined by builders as global records in the
  # Studio. Without definitions the system is dormant (docs/PARTIES.md).
  module Parties
    COND = { type: :json }.freeze
    VISIBILITIES = %w[public invite private].freeze
    POSITIONS = %w[leader assistant member].freeze
    REWARD_METHODS = %w[individual equal weighted level custom].freeze
    LOOT_METHODS = %w[free_for_all round_robin need_greed master individual contribution custom].freeze
    REWARD_KINDS = %w[currency stat resource reputation quest custom].freeze
    # What each permission needs at least (policy "permissions").
    PERMISSIONS = %w[invite kick announce ready mark gather retreat role recruit loot rewards visibility].freeze

    KINDS = {
      role: { record: "party_role", dsl: :party_role, fields: {
        "name" => { type: :string }, "abbrev" => { type: :string }, "description" => { type: :text },
        "color" => { type: :string }, "max" => { type: :int, min: 0, max: 100 }, "default" => { type: :bool },
        "order" => { type: :int }
      } },
      reward: { record: "party_reward", dsl: :party_reward, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: REWARD_KINDS },
        "target" => { type: :id }, "amount" => { type: :num, min: 0, max: 1_000_000_000 },
        "per" => { type: :choice, in: %w[defeat completion] }, "applies" => { type: :refs },
        "split" => { type: :bool }, "solo" => { type: :bool }, "rule" => { type: :id }, "order" => { type: :int }
      } },
      policy: { record: "party_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "max_size" => { type: :int, min: 2, max: 100 },
        "max_assistants" => { type: :int, min: 0, max: 20 }, "companions_count" => { type: :bool },
        "visibility" => { type: :choice, in: VISIBILITIES }, "requirements" => COND,
        "invite_seconds" => { type: :num, min: 5, max: 86_400 }, "invite_rate" => { type: :int, min: 1, max: 100 },
        "invite_cooldown" => { type: :num, min: 0, max: 86_400 }, "max_pending" => { type: :int, min: 1, max: 50 },
        "leader_grace" => { type: :num, min: 0, max: 86_400 }, "member_grace" => { type: :num, min: 0, max: 2_592_000 },
        "expire_seconds" => { type: :num, min: 0, max: 2_592_000 },
        "persistence" => { type: :choice, in: %w[none temporary persistent] },
        "history_size" => { type: :int, min: 0, max: 1000 }, "history_seconds" => { type: :num, min: 0, max: 2_592_000 },
        "comm" => { type: :hash }, "permissions" => { type: :hash }, "show_location" => { type: :choice, in: %w[party area never] },
        "resources" => { type: :ids }, "level_stat" => { type: :id }, "show_ranks" => { type: :bool },
        "ready_seconds" => { type: :num, min: 5, max: 3600 }, "mark_seconds" => { type: :num, min: 10, max: 86_400 },
        "follow" => { type: :bool }, "retreat" => { type: :bool }, "friendly_fire" => { type: :bool }, "allies" => { type: :bool },
        "rewards" => { type: :hash }, "loot" => { type: :hash }, "instances" => { type: :hash },
        "protocol_interval" => { type: :num, min: 0.1, max: 60 }, "name_length" => { type: :int, min: 0, max: 60 }
      } }
    }.freeze

    DEFAULT_PERMISSIONS = {
      "invite" => "assistant", "kick" => "assistant", "announce" => "assistant", "ready" => "assistant", "mark" => "assistant",
      "gather" => "assistant", "retreat" => "assistant", "role" => "assistant", "recruit" => "leader", "loot" => "leader",
      "rewards" => "leader", "visibility" => "leader"
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "max_size" => 6, "max_assistants" => 2, "companions_count" => false, "visibility" => "invite",
      "requirements" => nil, "invite_seconds" => 120.0, "invite_rate" => 6, "invite_cooldown" => 30.0, "max_pending" => 5,
      "leader_grace" => 60.0, "member_grace" => 0.0, "expire_seconds" => 3600.0, "persistence" => "temporary",
      "history_size" => 50, "history_seconds" => 86_400.0,
      # Who hears party chat: anywhere, the same universe (area prop), the
      # same area or room; never across instances (area prop "instance")
      # unless "instances": "any"; not those with a blocking flag; and
      # pack rules (party_comm_rule) may forbid more.
      "comm" => { "range" => "any", "instances" => "same", "block_flags" => %w[silenced], "rules" => [] },
      "permissions" => DEFAULT_PERMISSIONS, "show_location" => "party", "resources" => [], "level_stat" => nil,
      "show_ranks" => true, "ready_seconds" => 30.0, "mark_seconds" => 600.0, "follow" => true, "retreat" => true,
      "friendly_fire" => false, "allies" => true,
      # Encounter rewards (docs/PARTIES.md#rewards).
      "rewards" => {
        "method" => "weighted", "methods" => REWARD_METHODS, "proximity" => "area", "rooms" => 3, "idle_seconds" => 300.0,
        "offline" => false, "fallen" => false, "base" => 0.25, "min_contribution" => 0.0, "level_gap" => 10, "level_penalty" => 0.5,
        "heal_cap" => 1.0, "support_cap" => 20, "support_value" => 5.0, "rule" => nil
      },
      # Loot (docs/PARTIES.md#loot).
      "loot" => {
        "method" => "free_for_all", "methods" => LOOT_METHODS, "lock_seconds" => 120.0, "roll_seconds" => 30.0,
        "roll_quality" => nil, "deliver" => true, "rule" => nil
      },
      "instances" => { "replacement" => "leader", "reentry_seconds" => 600.0 },
      "protocol_interval" => 0.5, "name_length" => 30
    }.freeze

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
        when :ids, :refs then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v)
      return Gear.json_value(v, name) if spec[:type] == :json

      Gear.field(name, spec, v)
    end

    # Studio record form checks (shape only; the rest when the draft is built).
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

    # The rank of a position (leader 2, assistant 1, member 0).
    def position_rank(pos) = { "leader" => 2, "assistant" => 1 }.fetch(pos.to_s, 0)
  end
end
